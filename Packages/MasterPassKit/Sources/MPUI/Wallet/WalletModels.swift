import Foundation
import Observation
import MPApplication
import MPDomain

public enum WalletRoute: Hashable { case detail(ItemID), account(ItemID, String), item(ItemID) }
public enum WalletSheet: String, Identifiable { case create, importMnemonic, importKey, watch; public var id: String { rawValue } }

@MainActor @Observable
public final class WalletListModel {
    public private(set) var rows: [ItemRow] = []
    public let router = Router<WalletRoute, WalletSheet>()
    let ctx: VaultContext

    public init(ctx: VaultContext) { self.ctx = ctx }

    public var unbackedCount: Int {
        rows.filter { if case .wallet(let w) = $0.item.payload { !w.backedUp } else { false } }.count
    }

    public var firstUnbackedID: ItemID? {
        rows.first { if case .wallet(let w) = $0.item.payload { !w.backedUp } else { false } }?.id
    }

    public func load() async {
        do {
            rows = try await ctx.env.list(ItemQuery.live.kinds([.wallet]), in: ctx.session).map(ItemRow.init)
                .sorted { $0.item.createdAt < $1.item.createdAt }
        } catch { ctx.hud.error(error) }
    }

    public func archive(_ id: ItemID) async { await ctx.archive([id]) { [weak self] in await self?.load() } }
}

/// Create flow: name → 12/24 → passphrase → words → quiz (F-31).
@MainActor @Observable
public final class WalletCreateModel {
    public enum Step: Int, Comparable {
        case name, words, quiz, done
        public static func < (a: Step, b: Step) -> Bool { a.rawValue < b.rawValue }
    }

    public var name = L("我的钱包")
    public var wordCount = 12
    public var passphrase = ""
    public var chains: Set<Chain> = [.eth, .btc, .sol, .tron, .bsc]
    public private(set) var step: Step = .name
    public private(set) var words: [String] = []
    public private(set) var quizIndices: [Int] = []
    public var answers: [Int: String] = [:]
    public private(set) var walletID: ItemID?
    public private(set) var quizFailed = false
    let ctx: VaultContext

    public init(ctx: VaultContext) { self.ctx = ctx }

    public var canCreate: Bool { !name.trimmingCharacters(in: .whitespaces).isEmpty && !chains.isEmpty }

    /// Creates the wallet (unbacked) and loads its words for display.
    public func create() async {
        let orderedChains = Chain.allCases.filter(chains.contains)
        do {
            let id = try await ctx.env.createWallet(name: name.trimmingCharacters(in: .whitespaces), wordCount: wordCount,
                                                    passphrase: passphrase, chains: orderedChains, in: ctx.session)
            walletID = id
            guard case .wallet(let s)? = try await ctx.env.reveal(id, in: ctx.session), let e = s.entropy else { return }
            words = try ctx.env.services.walletKit.words(entropy: SecureBytes(copying: e))
            step = .words
        } catch { ctx.hud.error(error) }
    }

    public func startQuiz(indices: [Int]? = nil) {
        quizIndices = indices ?? Array((0..<words.count).shuffled().prefix(3)).sorted()
        answers = [:]
        step = .quiz
    }

    public func verifyQuiz() async {
        let ok = quizIndices.allSatisfy { i in
            answers[i]?.trimmingCharacters(in: .whitespaces).lowercased() == words[i]
        }
        guard ok, let walletID else { quizFailed = true; ctx.hud.error(L("单词不正确")); return }
        quizFailed = false
        await ctx.perform { try await ctx.env.markBackedUp(walletID, in: ctx.session) }
        words = []
        step = .done
        ctx.hud.show(L("钱包已备份"))
    }

    /// Skip: wallet stays marked 未备份.
    public func skip() {
        words = []
        step = .done
        ctx.hud.show(L("已创建钱包，尚未备份"))
    }
}

/// Import mnemonic with per-word suggestions and live checksum validation (F-32).
@MainActor @Observable
public final class MnemonicImportModel {
    public var name = L("导入的钱包")
    public var wordCount = 12 { didSet { resize() } }
    public var words: [String] = Array(repeating: "", count: 12)
    public var passphrase = ""
    public var focusedIndex: Int?
    let ctx: VaultContext

    public init(ctx: VaultContext) { self.ctx = ctx }

    private func resize() {
        if words.count < wordCount { words += Array(repeating: "", count: wordCount - words.count) }
        else { words = Array(words.prefix(wordCount)) }
    }

    public var kit: any WalletKit { ctx.env.services.walletKit }

    public func suggestions(for index: Int) -> [String] {
        guard words.indices.contains(index) else { return [] }
        let w = words[index].trimmingCharacters(in: .whitespaces).lowercased()
        guard !w.isEmpty, !kit.isWord(w) else { return [] }
        return kit.suggestions(prefix: w)
    }

    public func isInvalid(_ index: Int) -> Bool {
        let w = words[index].trimmingCharacters(in: .whitespaces).lowercased()
        return !w.isEmpty && kit.suggestions(prefix: w).isEmpty
    }

    public func pick(_ word: String, at index: Int) {
        words[index] = word
        focusedIndex = index + 1 < wordCount ? index + 1 : nil
    }

    /// Handles a typed space/return: autocomplete to the single suggestion, or split a pasted phrase.
    public func edit(_ value: String, at index: Int) {
        let parts = kit.normalize(pasted: value)
        if parts.count > 1 { paste(value); return }
        if value.hasSuffix(" ") || value.hasSuffix("\n") {
            let w = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let s = kit.isWord(w) ? [w] : kit.suggestions(prefix: w)
            if s.count == 1 { pick(s[0], at: index); return }
        }
        words[index] = value.lowercased()
    }

    public func paste(_ text: String) {
        let parts = kit.normalize(pasted: text)
        guard [12, 15, 18, 21, 24].contains(parts.count) else { ctx.hud.error(L("助记词数量应为 12/15/18/21/24")); return }
        wordCount = parts.count
        words = parts
        focusedIndex = nil
    }

    public var normalized: [String] { words.map { $0.trimmingCharacters(in: .whitespaces).lowercased() } }

    /// Live status line.
    public var status: (ok: Bool, text: String) {
        let filled = normalized.filter { !$0.isEmpty }.count
        if filled < wordCount { return (false, L("已输入 \(filled)/\(wordCount)")) }
        do { _ = try kit.entropy(words: normalized); return (true, L("校验通过")) }
        catch { return (false, ErrorPresenter.message(for: error)) }
    }

    public func save() async -> Bool {
        do {
            let entropy = try kit.entropy(words: normalized)
            _ = try await ctx.env.importMnemonic(name: name, entropy: entropy, passphrase: passphrase,
                                                 chains: Chain.allCases, in: ctx.session)
            ctx.hud.show(L("已导入钱包"))
            return true
        } catch { ctx.hud.error(error); return false }
    }
}

/// Import private key or add a watch address (F-33, F-34).
@MainActor @Observable
public final class SingleKeyImportModel {
    public var name = ""
    public var text = ""
    public var chain: Chain = .eth
    public let watchOnly: Bool
    let ctx: VaultContext

    public init(ctx: VaultContext, watchOnly: Bool) {
        self.ctx = ctx; self.watchOnly = watchOnly
        name = watchOnly ? L("观察地址") : L("私钥钱包")
    }

    public var isValid: Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return false }
        return watchOnly ? ctx.env.services.walletKit.validate(address: t, chain: chain) : true
    }

    public func save() async -> Bool {
        do {
            if watchOnly { _ = try await ctx.env.addWatch(name: name, address: text, chain: chain, in: ctx.session) }
            else { _ = try await ctx.env.importPrivateKey(name: name, privateKey: text, in: ctx.session) }
            ctx.hud.show(watchOnly ? L("已添加观察地址") : L("已导入私钥"))
            return true
        } catch { ctx.hud.error(error); return false }
    }
}

/// Wallet detail: accounts by chain, add / rename / hide, reveal, delete (F-36, F-38, F-39).
@MainActor @Observable
public final class WalletDetailModel {
    public private(set) var item: Item?
    public private(set) var wallet: Wallet?
    public var showHidden = false
    public private(set) var revealedWords: [String]?
    public private(set) var revealedKey: String?
    public private(set) var quizIndices: [Int] = []
    public var answers: [Int: String] = [:]
    public private(set) var quizFailed = false
    let id: ItemID
    let ctx: VaultContext

    public init(id: ItemID, ctx: VaultContext) { self.id = id; self.ctx = ctx }

    public var isArchived: Bool { item?.lifecycle.isArchived ?? false }

    public func load() async {
        item = await ctx.fetchItem(id)
        if case .wallet(let w)? = item?.payload { wallet = w }
    }

    /// Visible accounts grouped by chain, in `Chain.allCases` order.
    public var groups: [(chain: Chain, accounts: [WalletAccount])] {
        guard let wallet else { return [] }
        return Chain.allCases.compactMap { chain in
            let a = wallet.accounts.filter { $0.chain == chain && (showHidden || !$0.hidden) }
            return a.isEmpty ? nil : (chain, a)
        }
    }

    public var canDerive: Bool { wallet?.kind == .hd }

    public func nextPath(for chain: Chain) -> String {
        DerivationPath.path(for: chain, index: wallet?.nextIndex(for: chain) ?? 0)
    }

    public func addAccount(_ chain: Chain) async {
        do {
            let a = try await ctx.env.deriveAccount(wallet: id, chain: chain, in: ctx.session)
            ctx.hud.show(L("已添加 \(a.name)"))
        } catch { ctx.hud.error(error) }
        await load()
    }

    public func rename(_ name: String, account: String? = nil) async {
        await ctx.perform { try await ctx.env.renameWallet(id, account: account, name: name, in: ctx.session) }
        await load()
    }

    public func setHidden(_ account: String, _ hidden: Bool) async {
        await ctx.perform { try await ctx.env.setAccountHidden(id, account: account, hidden: hidden, in: ctx.session) }
        await load()
    }

    public func revealMnemonic() async {
        do {
            guard case .wallet(let s)? = try await ctx.env.reveal(id, confirmReason: L("查看助记词"), in: ctx.session),
                  let e = s.entropy else { return }
            revealedWords = try ctx.env.services.walletKit.words(entropy: SecureBytes(copying: e))
        } catch { ctx.hud.error(L("验证失败")) }
    }

    public func exportKey(_ account: WalletAccount) async {
        do {
            guard case .wallet(let s)? = try await ctx.env.reveal(id, confirmReason: L("导出私钥"), in: ctx.session) else { return }
            let kit = ctx.env.services.walletKit
            if let e = s.entropy {
                revealedKey = try kit.exportPrivateKey(entropy: SecureBytes(copying: e), passphrase: s.passphrase,
                                                       chain: account.chain, index: account.index)
            } else if let k = s.privateKey, let c = s.privateKeyChain {
                revealedKey = kit.formatImportedKey(k, chain: c)
            }
        } catch { ctx.hud.error(error) }
    }

    public func startBackupQuiz(indices: [Int]? = nil) {
        guard let words = revealedWords, !words.isEmpty else { return }
        quizIndices = indices ?? Array((0..<words.count).shuffled().prefix(3)).sorted()
        answers = [:]
        quizFailed = false
    }

    public func cancelBackupQuiz() {
        quizIndices = []
        answers = [:]
        quizFailed = false
    }

    public func verifyBackupQuiz() async -> Bool {
        guard let words = revealedWords, !quizIndices.isEmpty else { return false }
        let ok = quizIndices.allSatisfy { i in
            words.indices.contains(i) && answers[i]?.trimmingCharacters(in: .whitespaces).lowercased() == words[i]
        }
        guard ok else { quizFailed = true; ctx.hud.error(L("单词不正确")); return false }
        quizFailed = false
        guard await markBackedUp() else { return false }
        clearSecrets()
        return true
    }

    @discardableResult
    public func markBackedUp() async -> Bool {
        guard await ctx.perform({ try await ctx.env.markBackedUp(id, in: ctx.session) }) else { return false }
        ctx.hud.show(L("钱包已备份"))
        await load()
        return true
    }

    public func clearSecrets() {
        revealedWords = nil; revealedKey = nil
        quizIndices = []; answers = [:]; quizFailed = false
    }

    public func copyKey() { if let k = revealedKey { ctx.copy(k, label: L("私钥")) } }

    public func setArchived(_ archive: Bool) async {
        if archive { await ctx.archive([id]) { [weak self] in await self?.load() } }
        else { await ctx.unarchive([id]) { [weak self] in await self?.load() } }
    }

    public func delete() async -> Bool { await ctx.perform { try await ctx.env.delete([id], in: ctx.session) } }

    public func account(_ accountID: String) -> WalletAccount? { wallet?.accounts.first { $0.id == accountID } }
}

/// Splits an address for display with the first/last 6 characters highlighted (F-37).
public enum AddressFormatting {
    public static func parts(_ address: String) -> (head: String, middle: String, tail: String) {
        guard address.count > 12 else { return (address, "", "") }
        return (String(address.prefix(6)), String(address.dropFirst(6).dropLast(6)), String(address.suffix(6)))
    }
}
