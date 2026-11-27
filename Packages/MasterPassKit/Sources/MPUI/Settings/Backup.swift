import Foundation
import Observation
import MPApplication
import MPDomain

/// Remote backup settings (F-50…F-58).
@MainActor @Observable
public final class BackupModel {
    public enum Choice: String, CaseIterable, Identifiable { case off, icloud, webdav; public var id: String { rawValue } }

    /// Pending action gated behind a network-permission warning when transitioning out of offline mode.
    public enum NetworkAction: Equatable, Sendable {
        case apply(BackupConfiguration.Target)
        case testWebDAV(WebDAVConfig)
    }

    public private(set) var config = BackupConfiguration()
    public var choice: Choice = .off
    public var fileName: String
    public var serverURL = "https://"
    public var username = ""
    public var appPassword = ""
    public var filePath: String
    private var defaultICloudPath: String
    private var defaultWebDAVPath: String
    public private(set) var status: BackupStatus = .idle
    public private(set) var log: [BackupRecord] = []
    public private(set) var pending = 0
    public private(set) var applying = false
    public private(set) var testing = false
    public private(set) var testResult: String?
    /// Shown before the first network call when remote backup is currently off.
    public var networkWarning: NetworkAction?
    /// Remote exists → user must confirm overwrite (F-52).
    public var overwriteAsk: BackupConfiguration.Target?
    let ctx: VaultContext
    var service: any BackupService { ctx.env.services.backup }

    public init(ctx: VaultContext) {
        self.ctx = ctx
        let now = ctx.env.clock.now
        let icloud = BackupFileNaming.defaultICloudPath(for: now)
        let webdav = BackupFileNaming.defaultWebDAVPath(for: now)
        defaultICloudPath = icloud
        defaultWebDAVPath = webdav
        fileName = icloud
        filePath = webdav
    }

    public var isPaused: Bool { config.paused }

    public var networkWarningMessage: String {
        networkWarning.map(networkWarningMessage(for:)) ?? ""
    }

    public func networkWarningMessage(for action: NetworkAction) -> String {
        switch action {
        case .apply(.icloud):
            L("MasterPass 默认完全离线，从未请求网络权限。继续操作将访问 iCloud 云盘并触发系统网络权限，仅用于同步加密后的 vault.mpdb 备份文件。")
        case .apply(.webdav), .testWebDAV:
            L("MasterPass 默认完全离线，从未请求网络权限。继续操作将发起 HTTP/HTTPS 连接并触发系统网络权限，仅用于向你指定的 WebDAV 服务器传输加密数据库备份。")
        }
    }

    public func load() async {
        let stampDate = await ctx.env.lock.vaultCreatedAt() ?? ctx.env.clock.now
        defaultICloudPath = BackupFileNaming.defaultICloudPath(for: stampDate)
        defaultWebDAVPath = BackupFileNaming.defaultWebDAVPath(for: stampDate)
        config = (try? service.configuration()) ?? BackupConfiguration()
        switch config.target {
        case .icloud(let c)?: choice = .icloud; fileName = c.fileName; filePath = defaultWebDAVPath
        case .webdav(let w)?:
            choice = .webdav; serverURL = w.serverURL.absoluteString; username = w.username
            appPassword = w.password; filePath = w.filePath; fileName = defaultICloudPath
        case nil:
            choice = .off; fileName = defaultICloudPath; filePath = defaultWebDAVPath
        }
        await refreshStatus()
    }

    public func refreshStatus() async {
        status = await service.status()
        log = await service.log(limit: 20)
        pending = await service.pendingChangeCount()
    }

    /// Target described by the form, or nil for 不备份. Throws for invalid WebDAV input.
    public func formTarget() throws -> BackupConfiguration.Target? {
        switch choice {
        case .off: return nil
        case .icloud:
            let trimmed = fileName.trimmingCharacters(in: .whitespacesAndNewlines)
            return .icloud(ICloudConfig(fileName: trimmed.isEmpty ? defaultICloudPath : trimmed))
        case .webdav:
            guard let url = URL(string: serverURL.trimmingCharacters(in: .whitespaces)), url.host != nil else {
                throw UIError(L("服务器地址无效"))
            }
            let scheme = url.scheme?.lowercased()
            guard scheme == "http" || scheme == "https" else { throw BackupError.insecureURL }
            let trimmedPath = filePath.trimmingCharacters(in: .whitespacesAndNewlines)
            return .webdav(WebDAVConfig(serverURL: url, username: username, password: appPassword,
                                        filePath: trimmedPath.isEmpty ? defaultWebDAVPath : trimmedPath))
        }
    }

    /// Saves the location. Warns before the first network access when backup is currently off.
    public func apply() async {
        do {
            let target = try formTarget()
            if let target, config.target == nil {
                networkWarning = .apply(target)
                return
            }
            applying = true; defer { applying = false }
            try await proceedApply(target)
        } catch { ctx.hud.error(error) }
    }

    /// Runs the deferred action after the user explicitly consents to enabling network access.
    /// Accepts the action captured by SwiftUI's `alert(..., presenting:)` because `isPresented`
    /// clears `networkWarning` before the button's async task starts.
    public func confirmNetworkAccess(_ action: NetworkAction? = nil, afterDismissDelay: Duration? = nil) async {
        guard let resolved = action ?? networkWarning else { return }
        networkWarning = nil
        switch resolved {
        case .apply(let target):
            applying = true; defer { applying = false }
            if let delay = afterDismissDelay { try? await Task.sleep(for: delay) }
            do { try await proceedApply(target) } catch { ctx.hud.error(error) }
        case .testWebDAV(let w):
            testing = true
            if let delay = afterDismissDelay { try? await Task.sleep(for: delay) }
            await proceedTestWebDAV(w)
        }
    }

    public func cancelNetworkAccess() { networkWarning = nil }

    private func proceedApply(_ target: BackupConfiguration.Target?) async throws {
        if let target, target != config.target {
            let remote = try await service.probe(target)
            if remote.exists { overwriteAsk = target; return }
        }
        try commit(target)
    }

    public func confirmOverwrite(_ target: BackupConfiguration.Target? = nil) {
        guard let resolved = target ?? overwriteAsk else { return }
        overwriteAsk = nil
        do { try commit(resolved) } catch { ctx.hud.error(error) }
    }

    private func commit(_ target: BackupConfiguration.Target?) throws {
        try service.configure(target, autoBackup: config.autoBackup, allowCellular: config.allowCellular)
        config.target = target
        ctx.hud.show(target == nil ? L("已关闭远程备份") : L("已保存备份位置"))
        if target != nil { Task { await runNow() } }
    }

    public func setAutoBackup(_ on: Bool) async {
        do { try service.configure(config.target, autoBackup: on, allowCellular: config.allowCellular); config.autoBackup = on }
        catch { ctx.hud.error(error) }
    }

    public func setCellular(_ on: Bool) async {
        do { try service.configure(config.target, autoBackup: config.autoBackup, allowCellular: on); config.allowCellular = on }
        catch { ctx.hud.error(error) }
    }

    public func testConnection() async {
        do {
            guard case .webdav(let w)? = try formTarget() else { return }
            if config.target == nil {
                networkWarning = .testWebDAV(w)
                return
            }
            await proceedTestWebDAV(w)
        } catch { testResult = ErrorPresenter.message(for: error) }
    }

    private func proceedTestWebDAV(_ w: WebDAVConfig) async {
        testing = true; defer { testing = false }
        do {
            try await service.testWebDAV(w)
            testResult = L("连接成功，可以写入")
        } catch { testResult = ErrorPresenter.message(for: error) }
    }

    public func runNow() async {
        status = .uploading
        await service.runNow()
        await refreshStatus()
        if case .failed(let e) = status { ctx.hud.error(e) } else if status == .upToDate { ctx.hud.show(L("备份完成")) }
    }

    /// After restore: user confirms overwriting remote with restored data (F-70).
    public func resume() async {
        do { try service.resume(); config.paused = false; await runNow() } catch { ctx.hud.error(error) }
    }

    public var statusText: String {
        switch status {
        case .idle: config.target == nil ? L("未开启") : L("等待中")
        case .upToDate: L("已是最新")
        case .uploading: L("正在上传…")
        case .failed(let e): L("失败：\(ErrorPresenter.message(for: e))")
        case .paused: L("已暂停")
        case .off: L("未开启")
        }
    }
}

#if os(iOS)
import SwiftUI

struct BackupView: View {
    @State var model: BackupModel

    var body: some View {
        Form {
            if model.isPaused {
                Section {
                    VStack(alignment: .leading, spacing: Metrics.rowSpacing) {
                        Label("从备份恢复后，自动备份已暂停", systemImage: "pause.circle.fill").foregroundStyle(.orange)
                        Text("确认后会用本机恢复的数据覆盖远端文件。").font(.footnote).foregroundStyle(.secondary)
                        Button("恢复自动备份并覆盖远端") { Task { await model.resume() } }
                    }
                }
            }
            locationSection
            if model.choice == .webdav { webdavSection }
            if model.choice != .off {
                Section {
                    Toggle("修改后自动备份", isOn: Binding(get: { model.config.autoBackup }, set: { v in Task { await model.setAutoBackup(v) } }))
                    Toggle("允许使用蜂窝数据", isOn: Binding(get: { model.config.allowCellular }, set: { v in Task { await model.setCellular(v) } }))
                }
                statusSection
                logSection
            }
        }
        .mpForm()
        .subpage("远程备份")
        .alert("即将开启网络权限",
               isPresented: Binding(get: { model.networkWarning != nil }, set: { if !$0 { model.cancelNetworkAccess() } }),
               presenting: model.networkWarning) { action in
            Button("取消", role: .cancel) { model.cancelNetworkAccess() }
            Button("继续并允许联网") {
                Task { await model.confirmNetworkAccess(action, afterDismissDelay: .milliseconds(350)) }
            }
        } message: { action in
            Text(model.networkWarningMessage(for: action))
        }
        .confirmationDialog("远端已有同名文件，将被覆盖",
                            isPresented: Binding(get: { model.overwriteAsk != nil }, set: { if !$0 { model.overwriteAsk = nil } }),
                            titleVisibility: .visible,
                            presenting: model.overwriteAsk) { target in
            Button("覆盖远端文件", role: .destructive) { model.confirmOverwrite(target) }
        }
        .task { await model.load() }
        .refreshable { await model.refreshStatus() }
    }

    private var locationSection: some View {
        Section {
            Picker("备份位置", selection: $model.choice) {
                Text("不备份").tag(BackupModel.Choice.off)
                Text("iCloud 云盘").tag(BackupModel.Choice.icloud)
                Text("WebDAV").tag(BackupModel.Choice.webdav)
            }
            if model.choice == .icloud {
                TextField("文件路径", text: $model.fileName).textInputAutocapitalization(.never).autocorrectionDisabled()
            }
            Button { Task { await model.apply() } } label: {
                HStack { Text("保存位置"); Spacer(); if model.applying { ProgressView() } }
            }
            .disabled(model.applying)
        } footer: {
            if model.config.target == nil && model.choice == .off {
                Text("当前处于完全离线模式，App 不会请求或使用任何网络权限。")
            } else {
                Text("备份是单向覆盖：每次上传都会替换远端同名文件，App 从不下载远端数据。多台设备请使用不同的文件名，否则后上传的会覆盖先上传的。")
            }
        }
    }

    private var webdavSection: some View {
        Section("WebDAV") {
            TextField("服务器（http:// 或 https://）", text: $model.serverURL).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
            TextField("用户名", text: $model.username).textInputAutocapitalization(.never).autocorrectionDisabled()
            SecureField("应用密码", text: $model.appPassword)
            TextField("文件路径", text: $model.filePath).textInputAutocapitalization(.never).autocorrectionDisabled()
            Button { Task { await model.testConnection() } } label: {
                HStack { Text("测试连接"); Spacer(); if model.testing { ProgressView() } }
            }
            if let r = model.testResult { Text(r).font(.footnote).foregroundStyle(.secondary) }
        }
    }

    private var statusSection: some View {
        Section {
            LabeledContent("状态", value: model.statusText)
            LabeledContent("未备份的改动", value: L("\(model.pending) 项"))
            Button { Task { await model.runNow() } } label: {
                HStack { Text("立即备份"); Spacer(); if model.status == .uploading { ProgressView() } }
            }
            .disabled(model.status == .uploading || model.config.target == nil)
        } header: {
            Text("状态")
        } footer: {
            if model.config.target == nil {
                Text("请先点击上方“保存位置”以启用远程备份。")
            }
        }
    }

    private var logSection: some View {
        Section("最近 20 次备份") {
            if model.log.isEmpty { Text("暂无记录").foregroundStyle(.secondary) }
            ForEach(model.log) { r in
                VStack(alignment: .leading, spacing: Metrics.textSpacing) {
                    HStack(spacing: Metrics.rowSpacing) {
                        Image(systemName: r.result == .ok ? "checkmark.circle.fill" : r.result == .running ? "clock" : "xmark.circle.fill")
                            .foregroundStyle(r.result == .ok ? .green : r.result == .running ? .secondary : .red)
                        Text(r.startedAt.formatted(date: .abbreviated, time: .shortened)).font(.body)
                        Spacer()
                        Text(r.target == .icloud ? "iCloud" : "WebDAV").font(.subheadline).foregroundStyle(.secondary)
                    }
                    HStack {
                        if let b = r.bytes { Text(ByteCountFormatter.string(fromByteCount: b, countStyle: .file)) }
                        if let e = r.error { Text(e).foregroundStyle(.red) }
                    }
                    .font(.subheadline).foregroundStyle(.secondary)
                }
            }
        }
    }
}
#endif
