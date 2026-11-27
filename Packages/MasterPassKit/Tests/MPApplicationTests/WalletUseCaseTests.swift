import Foundation
import MPDomain
import MPDomainTesting
import Testing
@testable import MPApplication

struct FakeWalletServices: WalletServices {
    func makeEntropy(wordCount: Int) throws(WalletError) -> SecureBytes {
        guard [12, 15, 18, 21, 24].contains(wordCount) else { throw .invalidWordCount }
        return SecureBytes(copying: Data(repeating: 1, count: wordCount / 3 * 4))
    }
    func account(entropy: SecureBytes, passphrase: String?, chain: Chain, index: UInt32) throws(WalletError) -> WalletAccount {
        if chain == .sol && passphrase == "fail" { throw .derivationFailed }
        return WalletAccount(chain: chain, index: index, path: DerivationPath.path(for: chain, index: index), name: "",
                             address: "\(chain.rawValue)-\(index)-\(passphrase ?? "")-\(entropy.count)")
    }
    func importPrivateKey(_ text: String) throws(WalletError) -> (chain: Chain, key: SecureBytes, address: String) {
        guard text.hasPrefix("0x") else { throw .invalidPrivateKey }
        return (.eth, SecureBytes(copying: Data(repeating: 2, count: 32)), "0xaddr")
    }
    func validate(address: String, chain: Chain) -> Bool { address.hasPrefix("0x") }
}

@Suite struct WalletUseCaseTests {
    let svc = FakeWalletServices()

    func wallet(_ h: ItemHarness, _ id: ItemID) async -> Wallet? {
        if case .wallet(let w)? = await h.store.rows[id]?.item.payload { return w }
        return nil
    }

    @Test func createAndDerive() async throws {
        let h = try ItemHarness()
        let id = try await CreateWallet(services: svc, store: h.store, events: h.events, clock: h.clock)(
            name: "Main", wordCount: 12, passphrase: "", chains: [.eth, .btc], in: h.session)
        let w = try #require(await wallet(h, id))
        #expect(w.kind == .hd && !w.backedUp && !w.hasPassphrase)
        #expect(w.accounts.map(\.name) == ["Ethereum 1", "Bitcoin 1"])
        guard case .wallet(let s)? = await h.store.rows[id]?.secret else { Issue.record(); return }
        #expect(s.entropy?.count == 16 && s.passphrase == nil)
        let derive = DeriveAccount(services: svc, store: h.store, events: h.events, clock: h.clock)
        let a = try await derive(wallet: id, chain: .eth, in: h.session)
        #expect(a.index == 1 && a.name == "Ethereum 2" && a.path == "m/44'/60'/0'/0/1")
        #expect(try await derive(wallet: id, chain: .sol, in: h.session).index == 0)
        #expect(await wallet(h, id)?.accounts.count == 4)
        try await MarkWalletBackedUp(store: h.store, events: h.events, clock: h.clock)(id, in: h.session)
        #expect(await wallet(h, id)?.backedUp == true)
    }

    @Test func createErrors() async throws {
        let h = try ItemHarness()
        let create = CreateWallet(services: svc, store: h.store, events: h.events, clock: h.clock)
        await #expect(throws: WalletUseCaseError.wallet(.invalidWordCount)) {
            _ = try await create(name: "x", wordCount: 13, passphrase: nil, chains: [.eth], in: h.session)
        }
        await #expect(throws: WalletUseCaseError.vault(.invalidInput)) {
            _ = try await create(name: "x", wordCount: 12, passphrase: nil, chains: [], in: h.session)
        }
        await #expect(throws: WalletUseCaseError.wallet(.derivationFailed)) {
            _ = try await create(name: "x", wordCount: 12, passphrase: "fail", chains: [.sol], in: h.session)
        }
        h.keys.wipe()
        await #expect(throws: WalletUseCaseError.vault(.locked)) {
            _ = try await create(name: "x", wordCount: 12, passphrase: nil, chains: [.eth], in: h.session)
        }
        #expect(await h.store.rows.isEmpty)
    }

    @Test func importMnemonicWithPassphrase() async throws {
        let h = try ItemHarness()
        let id = try await ImportMnemonic(services: svc, store: h.store, events: h.events, clock: h.clock)(
            name: "Old", entropy: SecureBytes(copying: Data(repeating: 3, count: 32)), passphrase: "pp", chains: [.sol], in: h.session)
        let w = try #require(await wallet(h, id))
        #expect(w.backedUp && w.hasPassphrase)
        #expect(w.accounts.first?.address == "SOL-0-pp-32")
    }

    @Test func importPrivateKeyAndWatch() async throws {
        let h = try ItemHarness()
        let imp = ImportPrivateKey(services: svc, store: h.store, events: h.events, clock: h.clock)
        let id = try await imp(name: "K", privateKey: "0xabc", in: h.session)
        #expect(await wallet(h, id)?.kind == .privateKey)
        guard case .wallet(let s)? = await h.store.rows[id]?.secret else { Issue.record(); return }
        #expect(s.privateKeyChain == .eth && s.privateKey?.count == 32)
        await #expect(throws: WalletUseCaseError.wallet(.invalidPrivateKey)) { _ = try await imp(name: "K", privateKey: "zz", in: h.session) }
        await #expect(throws: WalletUseCaseError.wallet(.unsupported)) {
            _ = try await DeriveAccount(services: svc, store: h.store, events: h.events, clock: h.clock)(wallet: id, chain: .eth, in: h.session)
        }
        let watch = AddWatchAddress(services: svc, store: h.store, events: h.events, clock: h.clock)
        let wid = try await watch(name: "W", address: " 0xdead ", chain: .eth, in: h.session)
        #expect(await wallet(h, wid)?.accounts.first?.address == "0xdead")
        #expect(await h.store.rows[wid]?.secret == nil)
        await #expect(throws: WalletUseCaseError.wallet(.invalidAddress)) { _ = try await watch(name: "W", address: "bad", chain: .eth, in: h.session) }
    }

    @Test func renameAndHide() async throws {
        let h = try ItemHarness()
        let id = try await CreateWallet(services: svc, store: h.store, events: h.events, clock: h.clock)(
            name: "Main", wordCount: 12, passphrase: nil, chains: [.eth], in: h.session)
        let acct = try #require(await wallet(h, id)?.accounts.first?.id)
        let rename = RenameWallet(store: h.store, events: h.events, clock: h.clock)
        try await rename(id, name: " Savings ", in: h.session)
        try await rename(id, account: acct, name: "Hot", in: h.session)
        #expect(await wallet(h, id)?.name == "Savings")
        #expect(await wallet(h, id)?.accounts.first?.name == "Hot")
        await #expect(throws: WalletUseCaseError.vault(.invalidInput)) { try await rename(id, name: "  ", in: h.session) }
        await #expect(throws: WalletUseCaseError.vault(.invalidInput)) { try await rename(id, account: "nope", name: "x", in: h.session) }
        let hide = SetAccountHidden(store: h.store, events: h.events, clock: h.clock)
        try await hide(id, account: acct, hidden: true, in: h.session)
        #expect(await wallet(h, id)?.accounts.first?.hidden == true)
        await #expect(throws: WalletUseCaseError.vault(.invalidInput)) { try await hide(id, account: "nope", hidden: true, in: h.session) }
        let missing = ItemID()
        await #expect(throws: WalletUseCaseError.vault(.notFound(missing))) { try await hide(missing, account: acct, hidden: true, in: h.session) }
        await #expect(throws: WalletUseCaseError.vault(.notFound(missing))) {
            _ = try await DeriveAccount(services: svc, store: h.store, events: h.events, clock: h.clock)(wallet: missing, chain: .eth, in: h.session)
        }
    }
}
