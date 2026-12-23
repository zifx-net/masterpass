import Foundation
import Observation
import MPApplication
import MPDomain

public enum SettingsRoute: Hashable {
    case generator, archive, trash, backup, recoveryKit, changePassword, importData, tabs, about, item(ItemID)
}

@MainActor @Observable
public final class SettingsModel {
    public let router = Router<SettingsRoute, NoSheet>()
    public private(set) var exportURL: URL?
    public private(set) var exporting = false
    let ctx: VaultContext

    public init(ctx: VaultContext) { self.ctx = ctx }

    public var settings: AppSettings { ctx.settings }
    public var biometricsAvailable: Bool { ctx.env.biometricsAvailable() }
    public var visibleTabCount: Int { ctx.settings.totalVisibleTabCount }

    public func isTabEnabled(_ tab: FeatureTab) -> Bool { ctx.settings.enabledTabs.contains(tab) }
    public func canDisable(_ tab: FeatureTab) -> Bool { ctx.settings.canDisable(tab) }

    @discardableResult
    public func setTab(_ tab: FeatureTab, enabled: Bool) async -> Bool {
        await ctx.setTab(tab, enabled: enabled)
    }

    public func update(_ change: (inout AppSettings) -> Void) async { await ctx.updateSettings(change) }

    /// Enabling Face ID needs the master password to rewrap VK into the Secure Enclave slot.
    public func setFaceID(_ on: Bool, password: String?) async -> Bool {
        do {
            if on {
                guard let password else { return false }
                try await ctx.env.lock.enableBiometrics(password: SecureBytes(utf8: password))
            } else {
                try await ctx.env.lock.disableBiometrics()
            }
            await update { $0.faceIDEnabled = on }
            ctx.hud.show(on ? L("已开启 Face ID") : L("已关闭 Face ID"))
            return true
        } catch { ctx.hud.error(error); return false }
    }

    public func lockNow() async { await ctx.app?.lock(reason: .manual) }

    /// Verifies the master password before creating a local encrypted snapshot for export.
    @discardableResult
    public func exportDatabase(password: String) async -> Bool {
        guard !password.isEmpty else { return false }
        exporting = true; defer { exporting = false }
        do {
            try await ctx.env.lock.verifyMasterPassword(SecureBytes(utf8: password))
            exportURL = try await ctx.env.services.exporter.exportDatabase()
            return true
        } catch {
            ctx.hud.error(error)
            return false
        }
    }

    public func clearExport() {
        if let url = exportURL { ctx.env.services.exporter.cleanupExport(url) }
        exportURL = nil
    }

    /// F-7: requires typing 抹掉 (localized, matching the `TypeToConfirm` prompt).
    public func wipe(confirmation: String) async {
        guard confirmation == L("抹掉") else { return }
        do {
            try? ctx.env.services.backup.configure(nil, autoBackup: true, allowCellular: false)
            try await ctx.env.lock.wipeLocalData()
            await ctx.app?.reset()
        } catch { ctx.hud.error(error) }
    }
}

/// Archive page: grouped by module, no search (F-48, F-49, F-49a).
@MainActor @Observable
public final class ArchiveModel {
    public static let order: [ItemKind] = [.login, .totp, .note, .wallet]
    public private(set) var groups: [(kind: ItemKind, rows: [ItemRow])] = []
    let ctx: VaultContext

    public init(ctx: VaultContext) { self.ctx = ctx }

    public var isEmpty: Bool { groups.isEmpty }

    public func load() async {
        do {
            let rows = try await ctx.env.list(.archive, in: ctx.session).map(ItemRow.init)
            groups = Self.order.compactMap { kind in
                let r = rows.filter { $0.kind == kind }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
                return r.isEmpty ? nil : (kind, r)
            }
        } catch { ctx.hud.error(error) }
    }

    public func unarchive(_ id: ItemID, cascade: Cascade) async {
        await ctx.unarchive([id], cascade: cascade) { [weak self] in await self?.load() }
    }
}

/// Recently deleted (30 days).
@MainActor @Observable
public final class TrashModel {
    public private(set) var rows: [ItemRow] = []
    let ctx: VaultContext

    public init(ctx: VaultContext) { self.ctx = ctx }

    public func load() async {
        do {
            rows = try await ctx.env.list(.trash, in: ctx.session).map(ItemRow.init)
                .sorted { ($0.daysRemaining(ctx.env.clock.now) ?? 0) < ($1.daysRemaining(ctx.env.clock.now) ?? 0) }
        } catch { ctx.hud.error(error) }
    }

    public func daysRemaining(_ row: ItemRow) -> Int { row.daysRemaining(ctx.env.clock.now) ?? 0 }

    public func restore(_ id: ItemID) async {
        if await ctx.perform({ try await ctx.env.restoreFromTrash([id], in: ctx.session) }) { ctx.hud.show(L("已恢复")) }
        await load()
    }

    public func deleteNow(_ id: ItemID) async {
        if await ctx.perform({ try await ctx.env.deletePermanently([id], in: ctx.session) }) { ctx.hud.show(L("已永久删除")) }
        await load()
    }

    public func emptyAll() async {
        await ctx.perform { try await ctx.env.deletePermanently(nil, in: ctx.session) }
        await load()
    }
}

extension ItemRow {
    func daysRemaining(_ now: Date) -> Int? { TrashPolicy.daysRemaining(item.lifecycle, now: now) }
}

/// Emergency kit: show current Secret Key, regenerate (F-6).
@MainActor @Observable
public final class RecoveryKitModel {
    public private(set) var secretKey: String?
    public private(set) var newKit: RecoveryKitDisplay?
    let ctx: VaultContext

    public init(ctx: VaultContext) { self.ctx = ctx }

    /// Verifies the master password before revealing the current Secret Key (prevents device-passcode fallback).
    @discardableResult
    public func reveal(password: String) async -> Bool {
        guard !password.isEmpty else { return false }
        do {
            try await ctx.env.lock.verifyMasterPassword(SecureBytes(utf8: password))
            secretKey = await ctx.env.services.recoveryKit.currentSecretKey()
            return secretKey != nil
        } catch {
            ctx.hud.error(error)
            return false
        }
    }

    public func regenerate(password: String) async {
        do {
            let kit = try await ctx.env.lock.regenerateRecoveryKit(password: SecureBytes(utf8: password))
            let svc = ctx.env.services.recoveryKit
            newKit = RecoveryKitDisplay(secretKey: svc.format(secretKey: kit.secretKey), recoveryCode: svc.format(recoveryCode: kit.recoveryCode))
            secretKey = newKit?.secretKey
            ctx.hud.show(L("已生成新的应急恢复包，旧包已失效"))
        } catch { ctx.hud.error(error) }
    }

    public func dismissKit() { newKit = nil }
}

@MainActor @Observable
public final class ChangePasswordModel {
    public var old = ""
    public var new = ""
    public var confirm = ""
    public private(set) var errorMessage: String?
    public private(set) var busy = false
    let ctx: VaultContext

    public init(ctx: VaultContext) { self.ctx = ctx }

    public var canSubmit: Bool { !old.isEmpty && new.count >= 8 && new == confirm && !busy }

    public func submit() async -> Bool {
        guard new.count >= 8 else { errorMessage = L("新密码至少 8 个字符"); return false }
        guard new == confirm else { errorMessage = L("两次输入的密码不一致"); return false }
        let oldSecret = SecureBytes(utf8: old)
        let newSecret = SecureBytes(utf8: new)
        old = ""
        busy = true; defer { busy = false }
        do {
            try await ctx.env.lock.changeMasterPassword(old: oldSecret, new: newSecret)
            new = ""
            confirm = ""
            errorMessage = nil
            ctx.hud.show(L("已更改主密码"))
            return true
        } catch {
            errorMessage = ErrorPresenter.message(for: error)
            return false
        }
    }
}

/// Import from other apps (F-71) and restore from vault.mpdb (F-70).
@MainActor @Observable
public final class ImportDataModel {
    public private(set) var busy = false
    public private(set) var summary: ImportSummary?
    public var restoreFile: URL?
    public var restorePassword = ""
    public var restoreSecretKey = ""
    public private(set) var restoreError: String?
    public var showICloudNetworkWarning = false
    public var showICloudRestore = false
    let ctx: VaultContext

    public init(ctx: VaultContext) { self.ctx = ctx }

    /// Whether remote backup has already been enabled (network consent already granted).
    public var isBackupNetworkEnabled: Bool {
        (try? ctx.env.services.backup.configuration().target) != nil
    }

    public func requestICloudRestore() {
        if isBackupNetworkEnabled {
            showICloudRestore = true
        } else {
            showICloudNetworkWarning = true
        }
    }

    public func confirmICloudNetworkAccess() {
        showICloudNetworkWarning = false
        showICloudRestore = true
    }

    public func didRestoreFromICloud() async {
        ctx.hud.show(L("已恢复保险库，自动备份已暂停"))
        await ctx.app?.lock(reason: .manual)
    }

    public func importFile(_ url: URL) async {
        busy = true; defer { busy = false }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let s = try await ctx.env.services.importer.importFile(url, in: ctx.session)
            summary = s
            ctx.hud.show(L("已导入 \(s.inserted) 项，合并 \(s.updated) 项"))
        } catch { ctx.hud.error(error) }
    }

    public var canRestore: Bool { restoreFile != nil && !restorePassword.isEmpty && !restoreSecretKey.isEmpty && !busy }

    /// Replaces the whole vault; on success the app returns to the lock screen.
    public func restore() async {
        guard let file = restoreFile else { return }
        busy = true; defer { busy = false }
        let scoped = file.startAccessingSecurityScopedResource()
        defer { if scoped { file.stopAccessingSecurityScopedResource() } }
        do {
            try await ctx.env.services.restore.restore(from: file, password: restorePassword, secretKey: restoreSecretKey)
            restoreError = nil
            ctx.hud.show(L("已恢复保险库，自动备份已暂停"))
            await ctx.app?.lock(reason: .manual)
        } catch { restoreError = ErrorPresenter.message(for: error) }
    }
}
