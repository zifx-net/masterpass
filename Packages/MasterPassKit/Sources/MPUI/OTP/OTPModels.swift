import Foundation
import Observation
import MPApplication
import MPDomain
import MPOTP

public enum OTPFormatting {
    /// "123456" → "123 456"; 8 digits → "1234 5678".
    public static func group(_ code: String) -> String {
        guard code.allSatisfy(\.isNumber), code.count >= 6 else { return code }
        let mid = code.count / 2
        return String(code.prefix(mid)) + " " + String(code.suffix(code.count - mid))
    }
}

/// One row: entry metadata and its seed (decrypted once on load).
public struct OTPRow: Identifiable, Sendable {
    public let id: ItemID
    public let item: Item
    public let entry: TOTPEntry
    public let seed: Data

    public func window(at date: Date) -> CodeWindow { TOTPGenerator.window(for: entry, seed: seed, at: date) }

    /// Tap copies the next code in the last 3 seconds (F-22).
    public func codeToCopy(at date: Date) -> String {
        let w = window(at: date)
        return w.secondsRemaining <= 3 ? w.next : w.current
    }
}

@MainActor @Observable
public final class OTPListModel {
    public enum Sheet: Identifiable, Hashable {
        case add, edit(ItemID)
        public var id: String { switch self { case .add: "add"; case .edit(let i): "edit-\(i)" } }
    }
    public enum Route: Hashable { case detail(ItemID), item(ItemID) }

    public private(set) var rows: [OTPRow] = []
    public let router = Router<Route, Sheet>()
    let ctx: VaultContext

    public init(ctx: VaultContext) { self.ctx = ctx }

    public var sortOrder: ItemSortOrder { ctx.settings.otpSort }
    public var favorites: [OTPRow] { rows.filter { $0.entry.favorite } }
    public var others: [OTPRow] { rows }

    public func load() async {
        do {
            let items = try await ctx.env.list(ItemQuery.live.kinds([.totp]), in: ctx.session)
            var out: [OTPRow] = []
            for item in items {
                guard case .totp(let e) = item.payload,
                      case .totp(let s)? = try await ctx.env.reveal(item.id, in: ctx.session) else { continue }
                out.append(OTPRow(id: item.id, item: item, entry: e, seed: s.seed))
            }
            rows = sorted(out)
        } catch { ctx.hud.error(error) }
    }

    public func setSortOrder(_ order: ItemSortOrder) async {
        guard ctx.settings.otpSort != order else { return }
        await ctx.updateSettings { $0.otpSort = order }
        rows = sorted(rows)
    }

    public func toggleFavorite(_ row: OTPRow) async {
        guard case .totp(var entry) = row.item.payload else { return }
        entry.favorite.toggle()
        var item = row.item
        item.payload = .totp(entry)
        await ctx.perform { try await ctx.env.save(item, secret: nil, in: ctx.session) }
        await load()
    }

    private func sorted(_ list: [OTPRow]) -> [OTPRow] {
        switch sortOrder {
        case .name:
            list.sorted {
                let cmp = $0.entry.issuer.localizedStandardCompare($1.entry.issuer)
                return cmp == .orderedSame ? $0.id.description < $1.id.description : cmp == .orderedAscending
            }
        case .updatedAt:
            list.sorted {
                if $0.item.updatedAt != $1.item.updatedAt { return $0.item.updatedAt > $1.item.updatedAt }
                return $0.entry.issuer.localizedStandardCompare($1.entry.issuer) == .orderedAscending
            }
        }
    }

    public func copy(_ row: OTPRow, at date: Date) { ctx.copy(row.codeToCopy(at: date), label: L("验证码")) }

    /// Drops every decrypted seed while the codes tab is not on screen.
    public func release() { rows = [] }

    public func archive(_ id: ItemID) async { await ctx.archive([id]) { [weak self] in await self?.load() } }
    public func delete(_ id: ItemID) async { await ctx.trash([id]) { [weak self] in await self?.load() } }
}

/// Add or edit a TOTP: manual Base32, `otpauth://` URI or `otpauth-migration://` batch (F-20, F-21).
///
/// Also embedded in the login editor (`embedded: true`): there issuer/account come from the login,
/// and the caller persists the result via `draft(issuer:account:)` together with the login.
@MainActor @Observable
public final class OTPAddModel {
    public enum Mode: String, CaseIterable, Identifiable { case manual, uri; public var id: String { rawValue } }

    public var mode: Mode = .manual
    public var issuer = ""
    public var account = ""
    public var secret = ""
    public var algorithm: OTPAlgorithm = .sha1
    public var digits = 6
    public var period = 30
    public var steam = false
    public var favorite = false
    public var uri = ""
    public private(set) var errorMessage: String?
    public private(set) var savedIDs: [ItemID] = []
    let ctx: VaultContext
    /// Existing TOTP being edited; `nil` when adding.
    public let editingID: ItemID?
    /// Inside the login editor: labels are hidden and taken from the login.
    public let embedded: Bool
    private var original: Item?

    public init(ctx: VaultContext, editing: ItemID? = nil, embedded: Bool = false) {
        self.ctx = ctx; self.editingID = editing; self.embedded = embedded
    }

    public var isEditing: Bool { editingID != nil }
    public var showsLabels: Bool { !embedded }
    /// Nothing entered yet (embedded editor: means "no 2FA").
    public var isBlank: Bool { secret.trimmingCharacters(in: .whitespaces).isEmpty && uri.trimmingCharacters(in: .whitespaces).isEmpty }

    public var canSave: Bool {
        switch mode {
        case .manual: (embedded || !issuer.trimmingCharacters(in: .whitespaces).isEmpty) && !secret.isEmpty
        case .uri: !uri.trimmingCharacters(in: .whitespaces).isEmpty
        }
    }

    /// Loads the entry being edited into the manual form (the seed is shown as Base32).
    public func load() async {
        guard let editingID, original == nil, let item = await ctx.fetchItem(editingID),
              case .totp(let e) = item.payload,
              case .totp(let s)? = try? await ctx.env.reveal(editingID, in: ctx.session) else { return }
        fill(entry: e, seed: s.seed)
        original = item
    }

    /// Prefills the form from an existing entry (used by the login editor too).
    public func fill(entry e: TOTPEntry, seed: Data) {
        mode = .manual
        issuer = e.issuer; account = e.account; algorithm = e.algorithm; digits = e.digits
        period = e.period; steam = e.style == .steam; favorite = e.favorite; secret = Base32.encode(seed)
    }

    /// Parses the current input into entries (no persistence).
    public func parsed() throws -> [(entry: TOTPEntry, seed: Data)] {
        switch mode {
        case .manual:
            let seed = try Base32.decode(secret.replacingOccurrences(of: " ", with: "").uppercased())
            guard OTPAuthURI.secretRange.contains(seed.count) else { throw OTPError.invalidSecret }
            let entry = TOTPEntry(issuer: issuer.trimmingCharacters(in: .whitespaces), account: account,
                                  algorithm: algorithm, digits: steam ? 5 : digits, period: period,
                                  style: steam ? .steam : .numeric, favorite: favorite)
            return [(entry, seed)]
        case .uri:
            let text = uri.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.lowercased().hasPrefix("otpauth-migration://") { return try MigrationPayload.parse(text) }
            return [try OTPAuthURI.parse(text)]
        }
    }

    /// One entry for the login editor; issuer/account default to the login's when the input has none.
    public func draft(issuer defaultIssuer: String, account defaultAccount: String) throws -> (entry: TOTPEntry, seed: Data) {
        guard let first = try parsed().first else { throw OTPError.invalidURI }
        var entry = first.entry
        if entry.issuer.isEmpty { entry.issuer = defaultIssuer }
        if entry.account.isEmpty { entry.account = defaultAccount }
        return (entry, first.seed)
    }

    /// Accepts a scanned or pasted payload.
    public func accept(scanned text: String) {
        mode = .uri
        uri = text
    }

    /// Live preview entries parsed from the current secret or URI input (empty while incomplete or invalid).
    public var previewEntries: [(entry: TOTPEntry, seed: Data)] {
        (try? parsed()) ?? []
    }

    /// Copies a live preview code (switching to the next code in the last 3 seconds, matching list behavior).
    public func copyPreview(_ item: (entry: TOTPEntry, seed: Data), at date: Date) {
        let w = TOTPGenerator.window(for: item.entry, seed: item.seed, at: date)
        ctx.copy(w.secondsRemaining <= 3 ? w.next : w.current, label: L("验证码"))
    }

    /// Saves all parsed entries (or the edited one); returns how many were written (0 on error).
    public func save() async -> Int {
        savedIDs = []
        let entries: [(entry: TOTPEntry, seed: Data)]
        do { entries = try parsed() } catch {
            errorMessage = ErrorPresenter.message(for: error)
            return 0
        }
        if let original, case .totp(let old) = original.payload, let first = entries.first {
            var entry = first.entry
            entry.linkedLogin = old.linkedLogin
            if mode == .uri { entry.favorite = old.favorite }
            var item = original
            item.payload = .totp(entry)
            let ok = await ctx.perform { try await ctx.env.save(item, secret: .totp(TOTPSecret(seed: first.seed)), in: ctx.session) }
            if ok {
                savedIDs = [item.id]
                ctx.hud.show(L("已存储"))
            }
            return ok ? 1 : 0
        }
        var created: [ItemID] = []
        for (entry, seed) in entries {
            let item = Item(createdAt: ctx.env.clock.now, payload: .totp(entry))
            if await ctx.perform({ try await ctx.env.save(item, secret: .totp(TOTPSecret(seed: seed)), in: ctx.session) }) {
                created.append(item.id)
            }
        }
        savedIDs = created
        if !created.isEmpty { ctx.hud.show(created.count == 1 ? L("已添加验证码") : L("已导入 \(created.count) 个验证码")) }
        return created.count
    }
}

/// Detail of one TOTP: code, owning login, archive, delete (F-24). Editing goes through `OTPAddModel`.
@MainActor @Observable
public final class OTPDetailModel {
    public private(set) var row: OTPRow?
    public private(set) var linkedLoginTitle: String?
    public let id: ItemID
    let ctx: VaultContext

    public init(id: ItemID, ctx: VaultContext) { self.id = id; self.ctx = ctx }

    public var isArchived: Bool { row?.item.lifecycle.isArchived ?? false }

    public func load() async {
        guard let item = await ctx.fetchItem(id), case .totp(let e) = item.payload,
              case .totp(let s)? = try? await ctx.env.reveal(id, in: ctx.session) else { return }
        row = OTPRow(id: id, item: item, entry: e, seed: s.seed)
        if let lid = e.linkedLogin { linkedLoginTitle = await ctx.fetchItem(lid)?.payload.displayTitle } else { linkedLoginTitle = nil }
    }

    public func copy(at date: Date) { if let row { ctx.copy(row.codeToCopy(at: date), label: L("验证码")) } }

    public func toggleFavorite() async {
        guard let row, case .totp(var entry) = row.item.payload else { return }
        entry.favorite.toggle()
        var item = row.item
        item.payload = .totp(entry)
        await ctx.perform { try await ctx.env.save(item, secret: nil, in: ctx.session) }
        await load()
    }

    /// Migration URI for exporting this entry (F-24).
    public func exportURI() async -> String? {
        guard let row, (try? await ctx.env.reveal(id, confirmReason: L("导出验证码"), in: ctx.session)) != nil else {
            ctx.hud.error(L("验证失败")); return nil
        }
        return OTPAuthURI.build(entry: row.entry, seed: row.seed)
    }

    public func setArchived(_ archive: Bool) async {
        if archive { await ctx.archive([id]) { [weak self] in await self?.load() } }
        else { await ctx.unarchive([id]) { [weak self] in await self?.load() } }
    }

    public func delete() async -> Bool { await ctx.perform { try await ctx.env.delete([id], in: ctx.session) } }
}
