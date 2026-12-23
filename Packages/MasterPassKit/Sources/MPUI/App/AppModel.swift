import Foundation
import Observation
import MPApplication
import MPDomain

/// Top-level state: loading → onboarding / locked → unlocked.
@MainActor @Observable
public final class AppModel {
    public enum Phase: Equatable {
        case loading, onboarding, locked, unlocked
    }

    public private(set) var phase: Phase = .loading
    public private(set) var context: VaultContext?
    /// Recovery kit shown once after creating a vault.
    public var pendingKit: RecoveryKitDisplay?
    public private(set) var unlockMessage: String?
    public private(set) var busy = false
    public var privacyCover = false

    public let env: AppEnvironment
    public let hud = HUDCenter()
    /// Non-secret navigation state (selected tab + route IDs) preserved across lock/unlock cycles.
    public let navigation = NavigationMemory()
    private var lastActivity = Date()
    private var backgroundedAt: Date?
    private var autoLockTask: Task<Void, Never>?

    public init(env: AppEnvironment) { self.env = env }

    public var biometricsAvailable: Bool { env.biometricsAvailable() }
    private var indexAttached = false

    public func start() async {
        guard phase == .loading else { return }
        if !indexAttached { await env.searchIndex.attach(to: env.events); indexAttached = true }
        phase = await env.vaultExists() ? .locked : .onboarding
        if phase == .locked, let pw = env.debugAutoUnlockPassword { await unlock(password: pw) }
    }

    // MARK: Create / unlock

    public func createVault(password: String, confirm: String) async {
        guard password.count >= 8 else { unlockMessage = L("主密码至少 8 个字符"); return }
        guard password == confirm else { unlockMessage = L("两次输入的密码不一致"); return }
        busy = true; defer { busy = false }
        do {
            let (session, kit) = try await env.lock.createVault(password: SecureBytes(utf8: password),
                                                                enableBiometrics: biometricsAvailable)
            // Clear any leftover backup target in Keychain from a wiped or uninstalled vault so
            // the brand-new vault can never auto-overwrite a previous backup file.
            try? env.services.backup.configure(nil, autoBackup: true, allowCellular: false)
            pendingKit = RecoveryKitDisplay(secretKey: env.services.recoveryKit.format(secretKey: kit.secretKey),
                                            recoveryCode: env.services.recoveryKit.format(recoveryCode: kit.recoveryCode))
            unlockMessage = nil
            await didUnlock(session)
        } catch { unlockMessage = ErrorPresenter.message(for: error) }
    }

    public func unlock(password: String) async {
        guard !password.isEmpty else { return }
        busy = true; defer { busy = false }
        do {
            let session = try await env.lock.unlock(password: SecureBytes(utf8: password))
            unlockMessage = nil
            await didUnlock(session)
        } catch {
            unlockMessage = ErrorPresenter.message(for: error)
            hud.error(unlockMessage ?? "")
        }
    }

    /// Unlocks using the offline emergency recovery code (no Secret Key required).
    @discardableResult
    public func unlock(recoveryCode: String) async -> Bool {
        let trimmed = recoveryCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        busy = true; defer { busy = false }
        do {
            let parsed = try env.services.recoveryKit.parseRecoveryCode(trimmed)
            let session = try await env.lock.unlock(recoveryCode: parsed)
            unlockMessage = nil
            await didUnlock(session)
            return true
        } catch {
            unlockMessage = ErrorPresenter.message(for: error)
            hud.error(unlockMessage ?? "")
            return false
        }
    }

    /// Whether the lock screen may automatically trigger Face ID on foreground entry.
    /// Armed on cold launch, background entry, and device lock; consumed before each prompt so
    /// manual lock ("立即锁定") or Face ID cancel/failure never loops on `.inactive` → `.active`.
    public private(set) var autoBiometricsAllowed = true
    private var sceneActive = true
    private var protectedDataAvailable = true

    /// Called by the lock screen when it appears or when the app returns to the foreground while locked.
    public func lockScreenAppeared() async {
        guard biometricsAvailable, phase == .locked, !busy,
              autoBiometricsAllowed, sceneActive, protectedDataAvailable, canPromptBiometrics() else { return }
        autoBiometricsAllowed = false            // once per foreground appearance; the button stays available
        await unlockWithBiometrics()
    }

    public func unlockWithBiometrics() async {
        guard biometricsAvailable, phase == .locked, !busy else { return }
        busy = true; defer { busy = false }
        do {
            let session = try await env.lock.unlockWithBiometrics(reason: L("解锁 MasterPass"))
            unlockMessage = nil
            await didUnlock(session)
        } catch {
            switch error {
            case .notInitialized, .authenticationCancelled, .invalidState: break   // nothing failed
            default: unlockMessage = L("Face ID 未通过，请输入主密码")
            }
        }
    }

    private func didUnlock(_ session: VaultSession) async {
        if let purged = try? await env.purgeExpiredTrash(in: session), purged > 0 {
            await env.events.publish(.lifecycleChanged([]))
        }
        let settings = (try? await env.loadSettings(in: session)) ?? .default
        let ctx = VaultContext(env: env, session: session, hud: hud, settings: settings, navigation: navigation,
                               insertIntoActiveInput: insertIntoActiveInput, app: self)
        await ctx.startObservingEvents()
        context = ctx
        autoBiometricsAllowed = false
        phase = .unlocked
        touch()
        await env.services.restore.finalizeIfNeeded()
    }

    // MARK: Lock

    public func lock(reason: LockReason = .manual) async {
        autoLockTask?.cancel()
        await env.lock.lock(reason: reason)       // keys wiped first: no further decryption possible
        await env.searchIndex.purge()             // decrypted search fields released with the session
        context?.stopObservingEvents()
        context?.ocrBuffer.clear()
        context = nil                             // drops every ViewModel and the secrets they hold
        pendingKit = nil
        unlockMessage = nil
        // Stay locked without immediately re-prompting while remaining in the foreground
        // (prevents "立即锁定" from unlocking itself); returning from background/device-lock re-arms it.
        autoBiometricsAllowed = false
        // A vault that was unlocked a moment ago exists: never route to onboarding from here.
        // (Reading the header can fail transiently, e.g. while the DB is suspended in the background.)
        phase = .locked
    }

    /// Memory warning (TECH §5.4): drop all decrypted data by locking.
    public func memoryWarning() async {
        guard phase == .unlocked else { return }
        await lock(reason: .memoryWarning)
    }

    /// Called after restoring a vault from onboarding: transitions directly to the lock screen.
    public func didRestoreVault() async {
        autoLockTask?.cancel()
        context?.stopObservingEvents()
        context?.ocrBuffer.clear()
        context = nil
        pendingKit = nil
        navigation.reset()
        unlockMessage = nil
        autoBiometricsAllowed = false
        phase = .locked
        hud.show(L("已恢复保险库，请输入主密码解锁"))
    }

    /// Called after wipe / restore: back to start.
    func reset() async {
        context?.stopObservingEvents()
        context?.ocrBuffer.clear()
        context = nil
        navigation.reset()
        phase = .loading
        await start()
    }

    /// Records user activity and (re)arms the auto-lock timer (F-2).
    public func touch() {
        lastActivity = env.clock.now
        autoLockTask?.cancel()
        guard let interval = context?.settings.autoLock, interval != .immediately else { return }
        autoLockTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(interval.rawValue))
            guard !Task.isCancelled, let self else { return }
            if AutoLockPolicy.shouldLock(lastActivity: self.lastActivity, now: self.env.clock.now, interval: interval) {
                await self.lock(reason: .timeout)
            }
        }
    }

    // MARK: Scene phase

    public func sceneBecameInactive() {
        privacyCover = true
        sceneActive = false
    }

    public func sceneEnteredBackground() async {
        privacyCover = true
        sceneActive = false
        backgroundedAt = env.clock.now
        if let settings = context?.settings, AutoLockPolicy.shouldLockOnBackground(settings: settings) {
            await lock(reason: .background)
        }
        // Re-arm automatic Face ID for the next foreground return whenever the vault is locked.
        if phase == .locked { autoBiometricsAllowed = true }
        await env.services.lifecycle.didEnterBackground()
    }

    public func sceneBecameActive() async {
        await env.services.lifecycle.willEnterForeground()
        if let since = backgroundedAt, let settings = context?.settings,
           AutoLockPolicy.shouldLock(lastActivity: since, now: env.clock.now, interval: settings.autoLock) {
            await lock(reason: .timeout)
            autoBiometricsAllowed = true
        }
        if phase == .unlocked, debuggerAttached() { await lock(reason: .manual) }   // TECH §5.6
        backgroundedAt = nil
        privacyCover = false
        sceneActive = true
        if canPromptBiometrics() { protectedDataAvailable = true }
        if phase == .unlocked { touch() }
        // Returning to the foreground while locked automatically triggers Face ID when armed.
        if phase == .locked { await lockScreenAppeared() }
    }

    /// Device locked by the user or system auto-lock: protected files are about to become unreadable (TECH §8).
    /// Marks the scene inactive and protected data unavailable BEFORE locking so `LockView.task` cannot
    /// trigger Face ID while the screen is locking; Face ID re-triggers only after device unlock + active foreground.
    public func protectedDataWillBecomeUnavailable() async {
        privacyCover = true
        sceneActive = false
        protectedDataAvailable = false
        guard phase == .unlocked else { return }
        await lock(reason: .background)
        autoBiometricsAllowed = true
    }

    /// Device unlocked by the user: protected data is readable again.
    public func protectedDataDidBecomeAvailable() async {
        protectedDataAvailable = true
        if phase == .locked, sceneActive { await lockScreenAppeared() }
    }

    /// Injected so tests can simulate an attached debugger.
    public var debuggerAttached: @MainActor () -> Bool = { false }
    /// Injected in `RootView` to confirm live UIApplication foreground & protected-data state before Face ID.
    public var canPromptBiometrics: @MainActor () -> Bool = { true }
    /// Injected in `RootView` to insert OCR buffer text directly into the currently focused text input.
    public var insertIntoActiveInput: @MainActor (String) -> Bool = { _ in false }
}

/// Display strings of a freshly generated emergency kit.
public struct RecoveryKitDisplay: Equatable, Identifiable, Sendable {
    public var id: String { secretKey }
    public let secretKey: String
    public let recoveryCode: String
}

/// Top-level tab identifier preserved across lock/unlock cycles.
public enum AppTab: Hashable, Sendable {
    case logins, otp, wallets, notes, settings

    public var featureTab: FeatureTab? {
        switch self {
        case .logins: .logins
        case .otp: .otp
        case .wallets: .wallets
        case .notes: .notes
        case .settings: nil
        }
    }

    public init(_ feature: FeatureTab) {
        switch feature {
        case .logins: self = .logins
        case .otp: self = .otp
        case .wallets: self = .wallets
        case .notes: self = .notes
        }
    }
}

/// Memory-only navigation state (tab selection + non-secret route IDs) preserved across lock/unlock
/// cycles so users return straight to the item they were viewing without re-searching.
/// Never stores decrypted fields, passwords, or search results.
@MainActor @Observable
public final class NavigationMemory {
    public var selectedTab: AppTab = .logins
    public var loginsPath: [LoginRoute] = []
    public var otpPath: [OTPListModel.Route] = []
    public var walletsPath: [WalletRoute] = []
    public var notesPath: [NoteListModel.Route] = []
    public var settingsPath: [SettingsRoute] = []

    public init() {}

    /// Drops unsaved new-note routes (`.editor(nil)`) so locking never reopens an empty draft.
    public func setNotesPath(_ path: [NoteListModel.Route]) {
        notesPath = path.filter { route in
            if case .editor(nil) = route { return false }
            return true
        }
    }

    /// Excludes high-sensitivity settings pages from automatic restoration after re-unlock.
    public func setSettingsPath(_ path: [SettingsRoute]) {
        settingsPath = path.filter { route in
            switch route {
            case .recoveryKit, .changePassword: false
            default: true
            }
        }
    }

    public func reset() {
        selectedTab = .logins
        loginsPath = []
        otpPath = []
        walletsPath = []
        notesPath = []
        settingsPath = []
    }
}

/// Unlocked-state dependencies shared by all screens.
@MainActor @Observable
public final class VaultContext {
    /// Upper bound for OCR clipboard expiration even if user sets clipboardClear to `.never`.
    public static let maxOCRClipboardSeconds = 120

    public let env: AppEnvironment
    public let session: VaultSession
    public let hud: HUDCenter
    public var settings: AppSettings
    public let navigation: NavigationMemory
    public let ocrBuffer = OCRBuffer()
    /// Incremented whenever any item or lifecycle change is published on `env.events`,
    /// so mounted list tabs stay in sync with edits made in detail sheets, other tabs, or settings.
    public private(set) var itemsRevision = 0
    /// Incremented when a note is created outside `NotesTab` (e.g. from `OCRCaptureSheet`) so the list reloads.
    public private(set) var notesRevision = 0
    /// Attempts to insert text into the currently focused input; returns `false` if none is focused.
    public var insertIntoActiveInput: @MainActor (String) -> Bool
    weak var app: AppModel?
    private var eventTask: Task<Void, Never>?

    init(env: AppEnvironment, session: VaultSession, hud: HUDCenter, settings: AppSettings,
         navigation: NavigationMemory = NavigationMemory(),
         insertIntoActiveInput: @escaping @MainActor (String) -> Bool = { _ in false },
         app: AppModel?) {
        self.env = env; self.session = session; self.hud = hud; self.settings = settings
        self.navigation = navigation; self.insertIntoActiveInput = insertIntoActiveInput; self.app = app
        ensureSelectedTabEnabled()
    }

    public func isTabEnabled(_ tab: AppTab) -> Bool {
        guard let feature = tab.featureTab else { return true }
        return settings.enabledTabs.contains(feature)
    }

    public var firstEnabledTab: AppTab {
        settings.enabledTabs.first.map(AppTab.init) ?? .settings
    }

    /// Toggles visibility of a feature tab while enforcing at least 3 total menus (including Settings).
    @discardableResult
    public func setTab(_ tab: FeatureTab, enabled: Bool) async -> Bool {
        if enabled {
            guard !settings.enabledTabs.contains(tab) else { return true }
            await updateSettings { $0.enabledTabs = AppSettings.normalizedEnabledTabs($0.enabledTabs + [tab]) }
            return true
        } else {
            guard settings.canDisable(tab) else { return false }
            await updateSettings { $0.enabledTabs = AppSettings.normalizedEnabledTabs($0.enabledTabs.filter { $0 != tab }) }
            switch tab {
            case .logins: navigation.loginsPath = []
            case .otp: navigation.otpPath = []
            case .wallets: navigation.walletsPath = []
            case .notes: navigation.notesPath = []
            }
            return true
        }
    }

    private func ensureSelectedTabEnabled() {
        if !isTabEnabled(navigation.selectedTab) {
            navigation.selectedTab = firstEnabledTab
        }
    }

    /// Subscribes to `env.events` before returning so subsequent mutations bump `itemsRevision`.
    func startObservingEvents() async {
        guard eventTask == nil else { return }
        let stream = await env.events.stream()
        eventTask = Task { @MainActor [weak self] in
            for await event in stream {
                guard !Task.isCancelled, let self else { break }
                switch event {
                case .itemsChanged, .lifecycleChanged:
                    self.itemsRevision &+= 1
                case .locked, .unlocked, .backupStateChanged:
                    break
                }
            }
        }
    }

    func stopObservingEvents() {
        eventTask?.cancel()
        eventTask = nil
    }

    /// Copies with local-only + expiration and shows "N 秒后清除".
    public func copy(_ text: String, label: String) {
        let seconds = settings.clipboardClear == .never ? nil : settings.clipboardClear.rawValue
        env.services.clipboard.copy(text, expiresAfter: seconds)
        hud.show(seconds.map { L("已拷贝\(label)，\($0) 秒后清除") } ?? L("已拷贝\(label)"))
    }

    /// Copies OCR buffer text with local-only + bounded expiration (never permanent).
    public func copyFromOCRBuffer(_ text: String) {
        let configured = settings.clipboardClear == .never ? Self.maxOCRClipboardSeconds : settings.clipboardClear.rawValue
        let seconds = min(configured, Self.maxOCRClipboardSeconds)
        env.services.clipboard.copy(text, expiresAfter: seconds)
        hud.show(L("已拷贝 OCR 内容，\(seconds) 秒后清除"))
    }

    /// Inserts `text` directly into the currently focused input field if one is active;
    /// otherwise copies it into the local-only expiring clipboard. Returns `true` when inserted directly.
    @discardableResult
    public func applyOCRBufferLine(_ text: String) -> Bool {
        if insertIntoActiveInput(text) {
            hud.show(L("已填入输入框"))
            return true
        }
        copyFromOCRBuffer(text)
        return false
    }

    /// Saves verified OCR text as a new encrypted note and notifies `NotesTab` to reload.
    @discardableResult
    public func saveOCRNote(_ rawText: String) async -> Bool {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let title = trimmed.split(separator: "\n", maxSplits: 1).first
            .map { String($0).trimmingCharacters(in: .whitespaces) } ?? ""
        let item = Item(createdAt: env.clock.now, payload: .note(Note(title: title, pinned: false)))
        let ok = await perform {
            try await env.save(item, secret: .note(NoteSecret(body: trimmed)), in: session)
        }
        if ok {
            notesRevision &+= 1
            hud.show(L("已存为新笔记"))
        }
        return ok
    }

    public func updateSettings(_ change: (inout AppSettings) -> Void) async {
        var s = settings
        change(&s)
        s.enabledTabs = AppSettings.normalizedEnabledTabs(s.enabledTabs)
        settings = s
        ensureSelectedTabEnabled()
        do { try await env.saveSettings(s, in: session) } catch { hud.error(error) }
        app?.touch()
    }

    /// Runs `body`, reporting errors on the HUD. Returns false on failure.
    @discardableResult
    func perform(_ body: () async throws -> Void) async -> Bool {
        do { try await body(); return true } catch { hud.error(error); return false }
    }
}
