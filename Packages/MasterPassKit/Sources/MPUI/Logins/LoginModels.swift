import Foundation
import Observation
import MPApplication
import MPDomain
import MPOTP

public enum LoginRoute: Hashable { case detail(ItemID), history(ItemID), item(ItemID) }

public enum LoginSheet: Identifiable, Hashable {
    case edit(ItemID?)
    public var id: String {
        switch self { case .edit(let id): "edit-\(id?.description ?? "new")" }
    }
}

/// Password list. Search is shared across tabs: see `GlobalSearchModel`.
@MainActor @Observable
public final class LoginListModel {
    public private(set) var rows: [ItemRow] = []
    public let router = Router<LoginRoute, LoginSheet>()
    let ctx: VaultContext

    public init(ctx: VaultContext) { self.ctx = ctx }

    /// Favorites always stay in name order (unaffected by the global list sort setting).
    public var favorites: [ItemRow] { rows.filter(\.favorite) }
    /// Full list ordered according to `ctx.settings.listSort`.
    public var others: [ItemRow] {
        switch ctx.settings.listSort {
        case .name: rows
        case .updatedAt:
            rows.sorted {
                if $0.item.updatedAt != $1.item.updatedAt { return $0.item.updatedAt > $1.item.updatedAt }
                let cmp = $0.title.localizedStandardCompare($1.title)
                return cmp == .orderedSame ? $0.id.description < $1.id.description : cmp == .orderedAscending
            }
        }
    }

    public func load() async {
        do {
            rows = try await ctx.env.list(ItemQuery.live.kinds([.login]), in: ctx.session)
                .map(ItemRow.init)
                .sorted {
                    let cmp = $0.title.localizedStandardCompare($1.title)
                    return cmp == .orderedSame ? $0.id.description < $1.id.description : cmp == .orderedAscending
                }
        } catch { ctx.hud.error(error) }
    }

    public func copyPassword(_ id: ItemID) async {
        guard case .login(let s)? = try? await ctx.env.reveal(id, in: ctx.session) else { return }
        ctx.copy(s.password, label: L("密码"))
    }

    public func copyUsername(_ row: ItemRow) {
        guard case .login(let l) = row.item.payload else { return }
        ctx.copy(l.username, label: L("用户名"))
    }

    public func toggleFavorite(_ row: ItemRow) async {
        guard case .login(var l) = row.item.payload else { return }
        l.favorite.toggle()
        var item = row.item
        item.payload = .login(l)
        await ctx.perform { try await ctx.env.save(item, secret: nil, in: ctx.session) }
        await load()
    }

    public func archive(_ id: ItemID, cascade: Cascade) async {
        await ctx.archive([id], cascade: cascade) { [weak self] in await self?.load() }
    }

    public func delete(_ id: ItemID) async {
        await ctx.trash([id]) { [weak self] in await self?.load() }
    }
}

/// Login detail: reveal, copy, linked TOTP, archive (F-14, F-49a).
///
/// Secret lifetime (TECH §5.4): the decrypted `LoginSecret` is NOT loaded with the page. It is
/// decrypted only when the user reveals or copies, kept for at most `secretTTL`, then dropped.
/// Leaving the page (`releaseSecrets`) or locking (the whole context is released) drops it too.
@MainActor @Observable
public final class LoginDetailModel {
    public private(set) var item: Item?
    public private(set) var login: Login?
    /// Decrypted secret while any secret element is revealed; `nil` otherwise.
    public private(set) var secret: LoginSecret?
    public private(set) var revealed = false
    public private(set) var notesRevealed = false
    public private(set) var revealedFieldIDs: Set<String> = []
    public private(set) var totp: (entry: TOTPEntry, seed: Data)?
    public private(set) var linkedTOTPTitle: String?
    /// Non-secret facts shown without decrypting the secret part.
    public private(set) var hasNotes = false
    public private(set) var historyCount = 0
    let id: ItemID
    let ctx: VaultContext
    let secretTTL: Duration
    private var hideTask: Task<Void, Never>?

    public init(id: ItemID, ctx: VaultContext, secretTTL: Duration = .seconds(30)) {
        self.id = id; self.ctx = ctx; self.secretTTL = secretTTL
    }

    public var isArchived: Bool { item?.lifecycle.isArchived ?? false }
    public var revealedNotes: String? { notesRevealed ? secret?.notes : nil }
    private var anyRevealed: Bool { revealed || notesRevealed || !revealedFieldIDs.isEmpty }

    public func load() async {
        item = await ctx.fetchItem(id)
        if case .login(let l)? = item?.payload { login = l } else { login = nil }
        let validSecretFieldIDs = Set((login?.fields ?? []).filter(\.isSecret).map(\.id))
        revealedFieldIDs.formIntersection(validSecretFieldIDs)
        await loadTOTP()
        // Peek once for what the page layout needs, then drop the plaintext immediately.
        if case .login(let s)? = try? await ctx.env.reveal(id, in: ctx.session) {
            hasNotes = !s.notes.isEmpty; historyCount = s.history.count
            if !hasNotes { notesRevealed = false }
            if anyRevealed { secret = s } else { secret = nil }
        }
    }

    /// The TOTP seed stays decrypted while the page is open: codes refresh every second.
    private func loadTOTP() async {
        guard let tid = login?.linkedTOTP, case .totp(let entry)? = await ctx.fetchItem(tid)?.payload,
              case .totp(let s)? = try? await ctx.env.reveal(tid, in: ctx.session) else { totp = nil; return }
        totp = (entry, s.seed)
        linkedTOTPTitle = entry.issuer
    }

    public func code(at date: Date) -> CodeWindow? {
        guard let totp else { return nil }
        return TOTPGenerator.window(for: totp.entry, seed: totp.seed, at: date)
    }

    /// Toggles password visibility while unlocked (no extra Face ID); hides and releases after `secretTTL`.
    public func toggleReveal() async {
        if revealed {
            revealed = false
            syncSecretLifetime()
            return
        }
        guard await ensureSecret() else { return }
        revealed = true
        scheduleHide()
    }

    /// Toggles visibility of a single secret custom field independently; auto-hides after `secretTTL`.
    public func toggleFieldReveal(_ fieldID: String) async {
        if revealedFieldIDs.contains(fieldID) {
            revealedFieldIDs.remove(fieldID)
            syncSecretLifetime()
            return
        }
        guard await ensureSecret() else { return }
        revealedFieldIDs.insert(fieldID)
        scheduleHide()
    }

    public func isFieldRevealed(_ fieldID: String) -> Bool {
        revealedFieldIDs.contains(fieldID)
    }

    /// Toggles visibility of encrypted notes independently; auto-hides after `secretTTL`.
    public func toggleNotesReveal() async {
        if notesRevealed {
            notesRevealed = false
            syncSecretLifetime()
            return
        }
        guard await ensureSecret() else { return }
        notesRevealed = true
        scheduleHide()
    }

    /// Drops every decrypted value held by this page (on disappear, lock, memory warning).
    public func releaseSecrets() {
        hide()
        if totp != nil { totp = nil }
    }

    private func ensureSecret() async -> Bool {
        if secret != nil { return true }
        guard case .login(let s)? = try? await ctx.env.reveal(id, in: ctx.session) else { return false }
        secret = s
        return true
    }

    private func syncSecretLifetime() {
        if !anyRevealed { hide() }
    }

    private func hide() {
        hideTask?.cancel(); hideTask = nil
        if revealed { revealed = false }
        if notesRevealed { notesRevealed = false }
        if !revealedFieldIDs.isEmpty { revealedFieldIDs.removeAll() }
        if secret != nil { secret = nil }
    }

    private func scheduleHide() {
        hideTask?.cancel()
        let ttl = secretTTL
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: ttl)
            if !Task.isCancelled { self?.hide() }
        }
    }

    /// Decrypts just long enough to copy; nothing stays in the model.
    public func copyPassword() async {
        guard case .login(let s)? = try? await ctx.env.reveal(id, in: ctx.session) else { return }
        ctx.copy(s.password, label: L("密码"))
    }

    public func copyNotes() async {
        guard case .login(let s)? = try? await ctx.env.reveal(id, in: ctx.session), !s.notes.isEmpty else { return }
        ctx.copy(s.notes, label: L("备注"))
    }

    public func copyUsername() { if let u = login?.username { ctx.copy(u, label: L("用户名")) } }
    public func copyCode() { if let c = code(at: ctx.env.clock.now) { ctx.copy(c.current, label: L("验证码")) } }

    public func copy(field: CustomField) async {
        guard field.isSecret else { if let v = field.value { ctx.copy(v, label: field.key) }; return }
        guard case .login(let s)? = try? await ctx.env.reveal(id, in: ctx.session),
              let v = s.fieldValues[field.id] else { return }
        ctx.copy(v, label: field.key)
    }

    /// Shown value: secret fields only while that specific field is revealed.
    public func fieldValue(_ field: CustomField) -> String {
        guard field.isSecret else { return field.value ?? "" }
        return revealedFieldIDs.contains(field.id) ? (secret?.fieldValues[field.id] ?? "") : "••••••"
    }

    public var hasLinkedTOTP: Bool { login?.linkedTOTP != nil }

    public func setArchived(_ archive: Bool, cascade: Cascade) async {
        if archive {
            await ctx.archive([id], cascade: cascade) { [weak self] in await self?.load() }
        } else {
            await ctx.unarchive([id], cascade: cascade) { [weak self] in await self?.load() }
        }
    }

    public func delete() async -> Bool {
        await ctx.perform { try await ctx.env.delete([id], in: ctx.session) }
    }

    public static func openURL(_ s: String) -> URL? {
        let t = s.trimmingCharacters(in: .whitespaces)
        return URL(string: t.contains("://") ? t : "https://" + t)
    }
}

/// Create / edit login sheet (F-10, F-11). The login's 2FA is entered here (scan / Base32 / link)
/// and stored as its own TOTP item linked to the login, so it also shows on the 验证码 tab.
@MainActor @Observable
public final class LoginEditModel {
    public struct FieldDraft: Identifiable, Equatable {
        public var id: String = UUID().uuidString
        public var key: String
        public var value: String
        public var isSecret: Bool
    }

    public var title = ""
    public var username = ""
    public var password = ""
    public var urls: [String] = [""]
    public var notes = ""
    public var favorite = false
    public var fields: [FieldDraft] = []
    public var rules: GeneratorRules
    /// 2FA input; blank means the login has no 2FA.
    public let twoFactor: OTPAddModel
    public private(set) var saving = false
    public private(set) var errorMessage: String?
    public private(set) var savedID: ItemID?

    public let id: ItemID?
    let ctx: VaultContext
    private var original: Item?
    private var existingTOTP: Item?
    private var baseline: Snapshot?

    struct Snapshot: Equatable {
        var title, username, password, notes, otpSecret, otpURI: String
        var urls: [String]; var favorite: Bool; var fields: [FieldDraft]
    }

    public init(id: ItemID?, ctx: VaultContext) {
        self.id = id; self.ctx = ctx; rules = ctx.settings.generator
        twoFactor = OTPAddModel(ctx: ctx, embedded: true)
    }

    public var isNew: Bool { id == nil }
    public var hasTwoFactor: Bool { !twoFactor.isBlank }
    public var canSave: Bool { !title.trimmingCharacters(in: .whitespaces).isEmpty && !saving }
    public var hasChanges: Bool { baseline != snapshot }
    public var strength: Int { ctx.env.services.strength.score(password) }

    private var snapshot: Snapshot {
        Snapshot(title: title, username: username, password: password, notes: notes,
                 otpSecret: twoFactor.secret, otpURI: twoFactor.uri, urls: urls, favorite: favorite, fields: fields)
    }

    public func load() async {
        if let id, let item = await ctx.fetchItem(id), case .login(let l) = item.payload {
            original = item
            title = l.title; username = l.username; urls = l.urls.isEmpty ? [""] : l.urls
            favorite = l.favorite
            let secret: LoginSecret? = if case .login(let s)? = try? await ctx.env.reveal(id, in: ctx.session) { s } else { nil }
            password = secret?.password ?? ""; notes = secret?.notes ?? ""
            fields = l.fields.map {
                FieldDraft(id: $0.id, key: $0.key, value: $0.isSecret ? (secret?.fieldValues[$0.id] ?? "") : ($0.value ?? ""),
                           isSecret: $0.isSecret)
            }
            await loadTwoFactor(l.linkedTOTP)
        } else if password.isEmpty {
            password = ctx.env.services.generator.generate(rules)
        }
        baseline = snapshot
        if isNew { baseline?.password = "" }
    }

    private func loadTwoFactor(_ tid: ItemID?) async {
        guard let tid, let item = await ctx.fetchItem(tid), case .totp(let e) = item.payload,
              case .totp(let s)? = try? await ctx.env.reveal(tid, in: ctx.session) else { return }
        existingTOTP = item
        twoFactor.fill(entry: e, seed: s.seed)
    }

    public func generate() { password = ctx.env.services.generator.generate(rules) }

    public func addField() { fields.append(FieldDraft(key: "", value: "", isSecret: false)) }

    /// Clears the 2FA input; on save the existing TOTP item moves to Recently Deleted.
    public func removeTwoFactor() {
        twoFactor.secret = ""; twoFactor.uri = ""; twoFactor.mode = .manual
    }

    /// Saves the login, then creates / updates / removes its TOTP. Returns true on success.
    public func save() async -> Bool {
        guard canSave else { return false }
        let cleanTitle = title.trimmingCharacters(in: .whitespaces)
        let otp: (entry: TOTPEntry, seed: Data)?
        do { otp = hasTwoFactor ? try twoFactor.draft(issuer: cleanTitle, account: username) : nil } catch {
            errorMessage = ErrorPresenter.message(for: error)
            return false
        }
        errorMessage = nil
        savedID = nil
        saving = true; defer { saving = false }
        let loginItem = makeLoginItem(title: cleanTitle)
        let secret = makeSecret()
        let existing = existingTOTP
        return await ctx.perform {
            let saved = try await ctx.env.save(loginItem, secret: .login(secret), in: ctx.session)
            try await self.persistTwoFactor(otp, existing: existing, login: saved.id)
            self.savedID = saved.id
            ctx.hud.show(L("已存储"))
        }
    }

    private func makeLoginItem(title: String) -> Item {
        let cleanURLs = urls.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let keptFields = fields.filter { !$0.key.isEmpty }
        let linked: ItemID? = if case .login(let l)? = original?.payload { l.linkedTOTP } else { nil }
        let login = Login(title: title, urls: cleanURLs, username: username, favorite: favorite, linkedTOTP: linked,
                          fields: keptFields.map { CustomField(id: $0.id, key: $0.key, isSecret: $0.isSecret, value: $0.value) })
        return Item(id: id ?? ItemID(), createdAt: original?.createdAt ?? ctx.env.clock.now, payload: .login(login))
    }

    private func makeSecret() -> LoginSecret {
        var values: [String: String] = [:]
        for f in fields where f.isSecret && !f.key.isEmpty { values[f.id] = f.value }
        return LoginSecret(password: password, notes: notes, fieldValues: values)
    }

    /// Writes the login's TOTP item and keeps both sides linked.
    private func persistTwoFactor(_ otp: (entry: TOTPEntry, seed: Data)?, existing: Item?, login: ItemID) async throws {
        guard let otp else {
            if let existing {
                try await ctx.env.link(login: login, totp: nil, in: ctx.session)
                try await ctx.env.delete([existing.id], in: ctx.session)
            }
            return
        }
        var entry = otp.entry
        entry.linkedLogin = login
        if case .totp(let old)? = existing?.payload { entry.favorite = old.favorite }
        let item = Item(id: existing?.id ?? ItemID(), createdAt: existing?.createdAt ?? ctx.env.clock.now, payload: .totp(entry))
        let saved = try await ctx.env.save(item, secret: .totp(TOTPSecret(seed: otp.seed)), in: ctx.session)
        if existing == nil { try await ctx.env.link(login: login, totp: saved.id, in: ctx.session) }
    }
}

/// Password history list (F-12).
@MainActor @Observable
public final class PasswordHistoryModel {
    public private(set) var entries: [PasswordHistoryEntry] = []
    let id: ItemID
    let ctx: VaultContext
    public init(id: ItemID, ctx: VaultContext) { self.id = id; self.ctx = ctx }

    public func load() async {
        guard case .login(let s)? = try? await ctx.env.reveal(id, in: ctx.session) else { return }
        entries = s.history
    }

    public func copy(_ e: PasswordHistoryEntry) { ctx.copy(e.password, label: L("旧密码")) }

    /// Drops the decrypted history when the page goes away.
    public func release() { if !entries.isEmpty { entries = [] } }
}
