import Foundation
import MPDomain

/// Wallet crypto, implemented by MPWallet and injected so MPApplication stays independent of it.
public protocol WalletServices: Sendable {
    /// Fresh BIP39 entropy for 12/15/18/21/24 words.
    func makeEntropy(wordCount: Int) throws(WalletError) -> SecureBytes
    /// Derives the account at `index` for `chain` (name left for the caller to set).
    func account(entropy: SecureBytes, passphrase: String?, chain: Chain, index: UInt32) throws(WalletError) -> WalletAccount
    /// Parses a hex/base58 private key; returns its chain, raw key bytes and address.
    func importPrivateKey(_ text: String) throws(WalletError) -> (chain: Chain, key: SecureBytes, address: String)
    func validate(address: String, chain: Chain) -> Bool
}

/// Errors from wallet use cases: storage/session or wallet-specific.
public enum WalletUseCaseError: Error, Sendable, Equatable {
    case vault(VaultError)
    case wallet(WalletError)
}

/// Shared persistence helpers for wallet use cases.
struct WalletWriter: Sendable {
    let store: any ItemStore
    let events: EventBus
    let clock: any Clock

    func insert(_ wallet: Wallet, secret: WalletSecret?, in session: VaultSession) async throws(WalletUseCaseError) -> ItemID {
        let item = Item(createdAt: clock.now, payload: .wallet(wallet))
        do {
            try await store.transaction(in: session) { tx throws(VaultError) in
                try tx.upsert(item, secret: secret.map(SecretPayload.wallet))
            }
        } catch { throw .vault(error) }
        await events.publish(.itemsChanged([item.id]))
        return item.id
    }

    /// Loads a wallet body, applies `change`, writes it back in one transaction.
    func update(_ id: ItemID, in session: VaultSession,
                _ change: @Sendable (inout Wallet) throws(WalletUseCaseError) -> Void) async throws(WalletUseCaseError) {
        let now = clock.now
        do throws(VaultError) {
            try await store.transaction(in: session) { tx throws(VaultError) in
                guard var item = try tx.item(id), case .wallet(var w) = item.payload else { throw .notFound(id) }
                do throws(WalletUseCaseError) { try change(&w) } catch {
                    if case .vault(let v) = error { throw v }
                    throw .invalidInput
                }
                item.payload = .wallet(w); item.updatedAt = now
                try tx.upsert(item, secret: nil)
            }
        } catch { throw .vault(error) }
        await events.publish(.itemsChanged([id]))
    }
}

func defaultAccountName(_ chain: Chain, index: UInt32) -> String { "\(chain.displayName) \(index + 1)" }

/// Derives index-0 accounts for each chain.
func deriveInitial(_ services: any WalletServices, entropy: SecureBytes, passphrase: String?,
                   chains: [Chain]) throws(WalletUseCaseError) -> [WalletAccount] {
    guard !chains.isEmpty else { throw .vault(.invalidInput) }
    var out: [WalletAccount] = []
    for chain in chains {
        do {
            var a = try services.account(entropy: entropy, passphrase: passphrase, chain: chain, index: 0)
            a.name = defaultAccountName(chain, index: 0)
            out.append(a)
        } catch { throw .wallet(error) }
    }
    return out
}

/// Creates a new HD wallet with fresh entropy; `backedUp` starts false.
public struct CreateWallet: Sendable {
    let services: any WalletServices
    let writer: WalletWriter

    public init(services: any WalletServices, store: any ItemStore, events: EventBus, clock: any Clock) {
        self.services = services; writer = WalletWriter(store: store, events: events, clock: clock)
    }

    public func callAsFunction(name: String, wordCount: Int, passphrase: String?, chains: [Chain],
                               in session: VaultSession) async throws(WalletUseCaseError) -> ItemID {
        do { try session.ensureValid() } catch { throw .vault(error) }
        let entropy: SecureBytes
        do { entropy = try services.makeEntropy(wordCount: wordCount) } catch { throw .wallet(error) }
        let pass = passphrase.flatMap { $0.isEmpty ? nil : $0 }
        let accounts = try deriveInitial(services, entropy: entropy, passphrase: pass, chains: chains)
        let wallet = Wallet(name: name, kind: .hd, backedUp: false, hasPassphrase: pass != nil, accounts: accounts)
        return try await writer.insert(wallet, secret: WalletSecret(entropy: entropy.copyData(), passphrase: pass), in: session)
    }
}

/// Imports an existing mnemonic (already validated and converted to entropy); marked backed up.
public struct ImportMnemonic: Sendable {
    let services: any WalletServices
    let writer: WalletWriter

    public init(services: any WalletServices, store: any ItemStore, events: EventBus, clock: any Clock) {
        self.services = services; writer = WalletWriter(store: store, events: events, clock: clock)
    }

    public func callAsFunction(name: String, entropy: SecureBytes, passphrase: String?, chains: [Chain],
                               in session: VaultSession) async throws(WalletUseCaseError) -> ItemID {
        do { try session.ensureValid() } catch { throw .vault(error) }
        let pass = passphrase.flatMap { $0.isEmpty ? nil : $0 }
        let accounts = try deriveInitial(services, entropy: entropy, passphrase: pass, chains: chains)
        let wallet = Wallet(name: name, kind: .hd, backedUp: true, hasPassphrase: pass != nil, accounts: accounts)
        return try await writer.insert(wallet, secret: WalletSecret(entropy: entropy.copyData(), passphrase: pass), in: session)
    }
}

/// Imports a single private key as a one-account wallet.
public struct ImportPrivateKey: Sendable {
    let services: any WalletServices
    let writer: WalletWriter

    public init(services: any WalletServices, store: any ItemStore, events: EventBus, clock: any Clock) {
        self.services = services; writer = WalletWriter(store: store, events: events, clock: clock)
    }

    public func callAsFunction(name: String, privateKey: String, in session: VaultSession) async throws(WalletUseCaseError) -> ItemID {
        do { try session.ensureValid() } catch { throw .vault(error) }
        let parsed: (chain: Chain, key: SecureBytes, address: String)
        do { parsed = try services.importPrivateKey(privateKey) } catch { throw .wallet(error) }
        let account = WalletAccount(chain: parsed.chain, index: 0, path: "", name: defaultAccountName(parsed.chain, index: 0),
                                    address: parsed.address)
        let wallet = Wallet(name: name, kind: .privateKey, backedUp: true, accounts: [account])
        let secret = WalletSecret(privateKey: parsed.key.copyData(), privateKeyChain: parsed.chain)
        return try await writer.insert(wallet, secret: secret, in: session)
    }
}

/// Adds a watch-only address (no secret).
public struct AddWatchAddress: Sendable {
    let services: any WalletServices
    let writer: WalletWriter

    public init(services: any WalletServices, store: any ItemStore, events: EventBus, clock: any Clock) {
        self.services = services; writer = WalletWriter(store: store, events: events, clock: clock)
    }

    public func callAsFunction(name: String, address: String, chain: Chain, in session: VaultSession) async throws(WalletUseCaseError) -> ItemID {
        do { try session.ensureValid() } catch { throw .vault(error) }
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard services.validate(address: trimmed, chain: chain) else { throw .wallet(.invalidAddress) }
        let account = WalletAccount(chain: chain, index: 0, path: "", name: defaultAccountName(chain, index: 0), address: trimmed)
        return try await writer.insert(Wallet(name: name, kind: .watch, backedUp: true, accounts: [account]), secret: nil, in: session)
    }
}

/// Derives the next unused account index for a chain in an HD wallet (F-36).
public struct DeriveAccount: Sendable {
    let services: any WalletServices
    let store: any ItemStore
    let writer: WalletWriter

    public init(services: any WalletServices, store: any ItemStore, events: EventBus, clock: any Clock) {
        self.services = services; self.store = store; writer = WalletWriter(store: store, events: events, clock: clock)
    }

    public func callAsFunction(wallet id: ItemID, chain: Chain, in session: VaultSession) async throws(WalletUseCaseError) -> WalletAccount {
        let body: Item?
        let secret: SecretPayload?
        do {
            body = try await store.fetchAny(id, in: session)
            secret = try await store.secret(id, in: session)
        } catch { throw .vault(error) }
        guard case .wallet(let wallet)? = body?.payload else { throw .vault(.notFound(id)) }
        guard wallet.kind == .hd, case .wallet(let s)? = secret, let entropy = s.entropy else { throw .wallet(.unsupported) }
        let index = wallet.nextIndex(for: chain)
        var account: WalletAccount
        do {
            account = try services.account(entropy: SecureBytes(copying: entropy), passphrase: s.passphrase, chain: chain, index: index)
        } catch { throw .wallet(error) }
        account.name = defaultAccountName(chain, index: index)
        let newAccount = account
        try await writer.update(id, in: session) { w throws(WalletUseCaseError) in
            guard w.nextIndex(for: chain) == index else { throw .vault(.invalidState) }
            w.accounts.append(newAccount)
        }
        return newAccount
    }
}

/// Renames a wallet, or one of its accounts when `account` is given.
public struct RenameWallet: Sendable {
    let writer: WalletWriter
    public init(store: any ItemStore, events: EventBus, clock: any Clock) {
        writer = WalletWriter(store: store, events: events, clock: clock)
    }

    public func callAsFunction(_ id: ItemID, account: String? = nil, name: String,
                               in session: VaultSession) async throws(WalletUseCaseError) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw .vault(.invalidInput) }
        try await writer.update(id, in: session) { w throws(WalletUseCaseError) in
            guard let account else { w.name = trimmed; return }
            guard let i = w.accounts.firstIndex(where: { $0.id == account }) else { throw .vault(.invalidInput) }
            w.accounts[i].name = trimmed
        }
    }
}

/// Hides or shows an account in the wallet's list.
public struct SetAccountHidden: Sendable {
    let writer: WalletWriter
    public init(store: any ItemStore, events: EventBus, clock: any Clock) {
        writer = WalletWriter(store: store, events: events, clock: clock)
    }

    public func callAsFunction(_ id: ItemID, account: String, hidden: Bool, in session: VaultSession) async throws(WalletUseCaseError) {
        try await writer.update(id, in: session) { w throws(WalletUseCaseError) in
            guard let i = w.accounts.firstIndex(where: { $0.id == account }) else { throw .vault(.invalidInput) }
            w.accounts[i].hidden = hidden
        }
    }
}

/// Records that the user finished the backup quiz.
public struct MarkWalletBackedUp: Sendable {
    let writer: WalletWriter
    public init(store: any ItemStore, events: EventBus, clock: any Clock) {
        writer = WalletWriter(store: store, events: events, clock: clock)
    }

    public func callAsFunction(_ id: ItemID, in session: VaultSession) async throws(WalletUseCaseError) {
        try await writer.update(id, in: session) { w throws(WalletUseCaseError) in w.backedUp = true }
    }
}
