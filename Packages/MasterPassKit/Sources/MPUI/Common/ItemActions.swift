import Foundation
import MPApplication
import MPDomain

/// Archive / delete / restore with HUD undo, shared by every module.
extension VaultContext {
    public func archive(_ ids: [ItemID], cascade: Cascade = .itemOnly, onChange: @escaping @MainActor () async -> Void) async {
        let ok = await perform { try await env.archive(ids, archive: true, cascade: cascade, in: session) }
        guard ok else { return }
        await onChange()
        hud.show(L("已归档")) { [weak self] in
            guard let self else { return }
            await self.perform { try await self.env.archive(ids, archive: false, cascade: cascade, in: self.session) }
            await onChange()
        }
    }

    public func unarchive(_ ids: [ItemID], cascade: Cascade = .itemOnly, onChange: @escaping @MainActor () async -> Void) async {
        let ok = await perform { try await env.archive(ids, archive: false, cascade: cascade, in: session) }
        guard ok else { return }
        await onChange()
        hud.show(L("已移出归档"))
    }

    public func trash(_ ids: [ItemID], cascade: Cascade = .itemOnly, onChange: @escaping @MainActor () async -> Void) async {
        let ok = await perform { try await env.delete(ids, cascade: cascade, in: session) }
        guard ok else { return }
        await onChange()
        hud.show(L("已移到最近删除")) { [weak self] in
            guard let self else { return }
            let restored = (try? await self.env.list(.trash, in: self.session))?.map(\.id).filter(ids.contains) ?? ids
            await self.perform { try await self.env.restoreFromTrash(restored, in: self.session) }
            await onChange()
        }
    }

    /// Whether archiving this login should ask about its linked TOTP (F-49).
    func hasLinkedTOTP(_ item: Item) -> Bool {
        if case .login(let l) = item.payload { return l.linkedTOTP != nil }
        return false
    }
}

/// Display model for list rows (no secrets).
public struct ItemRow: Identifiable, Equatable, Sendable {
    public let id: ItemID
    public let kind: ItemKind
    public let title: String
    public let subtitle: String
    public let favorite: Bool
    public let hasLinkedTOTP: Bool
    public let item: Item

    public init(_ item: Item) {
        self.item = item
        id = item.id
        kind = item.kind
        title = item.payload.displayTitle.isEmpty ? L("未命名") : item.payload.displayTitle
        switch item.payload {
        case .login(let l):
            subtitle = l.username.isEmpty ? (l.urls.first ?? "") : l.username
            favorite = l.favorite; hasLinkedTOTP = l.linkedTOTP != nil
        case .totp(let t): subtitle = t.account; favorite = t.favorite; hasLinkedTOTP = false
        case .wallet(let w):
            subtitle = L("\(w.accounts.filter { !$0.hidden }.count) 个账户"); favorite = false; hasLinkedTOTP = false
        case .note(let n): subtitle = n.pinned ? L("已置顶") : ""; favorite = n.pinned; hasLinkedTOTP = false
        default: subtitle = ""; favorite = false; hasLinkedTOTP = false
        }
    }

    /// Initial shown in the avatar.
    public var initial: String { String(title.prefix(1)).uppercased() }

    public var kindLabel: String { ItemRow.label(kind) }

    public static func label(_ kind: ItemKind) -> String {
        switch kind {
        case .login: L("密码")
        case .totp: L("验证码")
        case .wallet: L("钱包")
        case .note: L("笔记")
        default: L("其他")
        }
    }
}

extension Lifecycle {
    public var isArchived: Bool { if case .archived = self { return true }; return false }
}

extension VaultContext {
    /// One item in any lifecycle bucket.
    func fetchItem(_ id: ItemID) async -> Item? {
        for q in [ItemQuery.live, .archive, .trash] {
            if let i = try? await env.list(q.ids([id]), in: session).first { return i }
        }
        return nil
    }
}
