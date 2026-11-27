import Foundation
import MPDomain

/// An existing vault login that imports may merge into.
public struct ExistingLogin: Sendable, Equatable {
    public let id: ItemID
    public var login: Login
    public var secret: LoginSecret
    public init(id: ItemID, login: Login, secret: LoginSecret) { self.id = id; self.login = login; self.secret = secret }
}

/// Result of a merge: new items to insert and existing logins to rewrite.
public struct ImportPlan: Sendable, Equatable {
    public var inserts: [ImportedItem]
    /// Updated logins keep their existing id; `totpURI` is any newly imported OTP URI.
    public var updates: [Update]

    public struct Update: Sendable, Equatable {
        public let id: ItemID
        public var login: Login
        public var secret: LoginSecret
        public var totpURI: String?
    }
}

/// Deduplicates imported logins against the vault by (host of first URL, lowercased username).
public enum ImportMerger {
    /// Merge key; nil when the login has neither a host nor a username (never deduplicated).
    public static func key(_ login: Login) -> String? {
        let host = login.urls.first.flatMap(host(of:)) ?? ""
        let user = login.username.trimmingCharacters(in: .whitespaces).lowercased()
        if host.isEmpty && user.isEmpty { return nil }
        return host + "\u{1F}" + user
    }

    static func host(of url: String) -> String? {
        let s = url.trimmingCharacters(in: .whitespaces)
        let withScheme = s.contains("://") ? s : "https://" + s
        guard var h = URLComponents(string: withScheme)?.host?.lowercased() else { return nil }
        if h.hasPrefix("www.") { h.removeFirst(4) }
        return h
    }

    /// Plans the import. Matching logins update the existing item: imported password becomes current and the
    /// replaced one goes to history; empty imported values never overwrite. Duplicates inside the import collapse.
    public static func plan(_ imported: [ImportedItem], existing: [ExistingLogin], now: Date) -> ImportPlan {
        var updates: [ImportPlan.Update] = []
        var updateIndex: [ItemID: Int] = [:]
        var byKey: [String: ExistingLogin] = [:]
        for e in existing { if let k = key(e.login), byKey[k] == nil { byKey[k] = e } }
        var inserts: [ImportedItem] = []
        var insertIndex: [String: Int] = [:]

        for item in imported {
            guard case let .login(login, secret, uri) = item, let k = key(login) else { inserts.append(item); continue }
            if let e = byKey[k] {
                let base = updateIndex[e.id].map { updates[$0] }
                    ?? ImportPlan.Update(id: e.id, login: e.login, secret: e.secret, totpURI: nil)
                let merged = merge(base, login, secret, uri, now: now)
                if let i = updateIndex[e.id] { updates[i] = merged } else {
                    updateIndex[e.id] = updates.count; updates.append(merged)
                }
            } else if let i = insertIndex[k], case let .login(l0, s0, u0) = inserts[i] {
                let m = merge(.init(id: ItemID(), login: l0, secret: s0, totpURI: u0), login, secret, uri, now: now)
                inserts[i] = .login(m.login, m.secret, totpURI: m.totpURI)
            } else {
                insertIndex[k] = inserts.count; inserts.append(item)
            }
        }
        updates.removeAll { u in
            existing.first { $0.id == u.id }.map { $0.login == u.login && $0.secret == u.secret && u.totpURI == nil } ?? false
        }
        return ImportPlan(inserts: inserts, updates: updates)
    }

    private static func merge(_ base: ImportPlan.Update, _ login: Login, _ secret: LoginSecret, _ uri: String?,
                              now: Date) -> ImportPlan.Update {
        var out = base
        if !secret.password.isEmpty, secret.password != base.secret.password {
            if !base.secret.password.isEmpty {
                out.secret.history.insert(PasswordHistoryEntry(password: base.secret.password, replacedAt: now), at: 0)
            }
            out.secret.password = secret.password
        }
        if !secret.notes.isEmpty, secret.notes != base.secret.notes {
            out.secret.notes = base.secret.notes.isEmpty ? secret.notes : base.secret.notes + "\n\n" + secret.notes
        }
        for u in login.urls where !out.login.urls.contains(u) { out.login.urls.append(u) }
        if out.login.title.isEmpty { out.login.title = login.title }
        for f in login.fields where !out.login.fields.contains(where: { $0.key == f.key }) {
            out.login.fields.append(f)
            if let v = secret.fieldValues[f.id] { out.secret.fieldValues[f.id] = v }
        }
        if let uri, out.totpURI == nil { out.totpURI = uri }
        return out
    }
}
