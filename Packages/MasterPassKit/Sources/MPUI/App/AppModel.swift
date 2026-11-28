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

    /// Whether the lock screen may show the Face ID prompt by itself (F-1: on app launch).
    /// Cleared by a manual lock (bug: "立即锁定" re-prompted and unlocked at once) and while the
    /// app is not active (bug: a prompt started in the background failed and showed an error).
    public private(set) var autoBiometricsAllowed = true
    private var sceneActive = true

    /// Called by the lock screen when it appears; prompts only if allowed and in the foreground.
    public func lockScreenAppeared() async {
        guard autoBiometricsAllowed, sceneActive else { return }
        autoBiometricsAllowed = false            // once per lock; the button stays available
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
        context = VaultContext(env: env, session: session, hud: hud, settings: settings, app: self)
        phase = .unlocked
        touch()
        await env.services.restore.finalizeIfNeeded()
    }

    // MARK: Lock

    public func lock(reason: LockReason = .manual) async {
        autoLockTask?.cancel()
        await env.lock.lock(reason: reason)       // keys wiped first: no further decryption possible
        await env.searchIndex.purge()             // decrypted search fields released with the session
        context = nil                             // drops every ViewModel and the secrets they hold
        pendingKit = nil
        unlockMessage = nil
        // Never auto-prompt Face ID after locking (manual, timeout, or background): wait for explicit tap.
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
        context = nil
        pendingKit = nil
        unlockMessage = nil
        autoBiometricsAllowed = false
        phase = .locked
        hud.show(L("已恢复保险库，请输入主密码解锁"))
    }

    /// Called after wipe / restore: back to start.
    func reset() async {
        context = nil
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
        await env.services.lifecycle.didEnterBackground()
    }

    public func sceneBecameActive() async {
        await env.services.lifecycle.willEnterForeground()
        if let since = backgroundedAt, let settings = context?.settings,
           AutoLockPolicy.shouldLock(lastActivity: since, now: env.clock.now, interval: settings.autoLock) {
            await lock(reason: .timeout)
        }
        if phase == .unlocked, debuggerAttached() { await lock(reason: .manual) }   // TECH §5.6
        backgroundedAt = nil
        privacyCover = false
        sceneActive = true
        if phase == .unlocked { touch() }
        // Back in the foreground on the lock screen: now the prompt can actually be shown (bug 5).
        if phase == .locked { await lockScreenAppeared() }
    }

    /// Device locked by the user: protected files are about to become unreadable (TECH §8).
    public func protectedDataWillBecomeUnavailable() async {
        guard phase == .unlocked else { return }
        await lock(reason: .background)
    }

    /// Injected so tests can simulate an attached debugger.
    public var debuggerAttached: @MainActor () -> Bool = { false }
}

/// Display strings of a freshly generated emergency kit.
public struct RecoveryKitDisplay: Equatable, Identifiable, Sendable {
    public var id: String { secretKey }
    public let secretKey: String
    public let recoveryCode: String
}

/// Unlocked-state dependencies shared by all screens.
@MainActor @Observable
public final class VaultContext {
    public let env: AppEnvironment
    public let session: VaultSession
    public let hud: HUDCenter
    public var settings: AppSettings
    weak var app: AppModel?

    init(env: AppEnvironment, session: VaultSession, hud: HUDCenter, settings: AppSettings, app: AppModel?) {
        self.env = env; self.session = session; self.hud = hud; self.settings = settings; self.app = app
    }

    /// Copies with local-only + expiration and shows "N 秒后清除".
    public func copy(_ text: String, label: String) {
        let seconds = settings.clipboardClear == .never ? nil : settings.clipboardClear.rawValue
        env.services.clipboard.copy(text, expiresAfter: seconds)
        hud.show(seconds.map { L("已拷贝\(label)，\($0) 秒后清除") } ?? L("已拷贝\(label)"))
    }

    public func updateSettings(_ change: (inout AppSettings) -> Void) async {
        var s = settings
        change(&s)
        settings = s
        do { try await env.saveSettings(s, in: session) } catch { hud.error(error) }
        app?.touch()
    }

    /// Runs `body`, reporting errors on the HUD. Returns false on failure.
    @discardableResult
    func perform(_ body: () async throws -> Void) async -> Bool {
        do { try await body(); return true } catch { hud.error(error); return false }
    }
}
