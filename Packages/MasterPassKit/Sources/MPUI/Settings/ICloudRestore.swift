import Foundation
import Observation
import MPDomain

/// Drives scanning, selecting, downloading, and restoring a `.mpdb` backup from iCloud Drive.
@MainActor @Observable
public final class ICloudRestoreModel {
    public private(set) var backups: [ICloudBackupFile] = []
    public var selected: ICloudBackupFile?
    public var password = ""
    public var secretKey = ""
    public private(set) var scanning = false
    public private(set) var hasScanned = false
    public private(set) var restoring = false
    public private(set) var scanError: String?
    public private(set) var restoreError: String?
    public let replacesExistingVault: Bool

    let service: any RestoreService
    let onRestored: @MainActor () async -> Void

    public init(service: any RestoreService, replacesExistingVault: Bool,
                onRestored: @escaping @MainActor () async -> Void) {
        self.service = service
        self.replacesExistingVault = replacesExistingVault
        self.onRestored = onRestored
    }

    public var canRestore: Bool {
        selected != nil && !password.isEmpty && !secretKey.isEmpty && !restoring && !scanning
    }

    public func scan() async {
        scanning = true
        scanError = nil
        defer { scanning = false; hasScanned = true }
        do {
            let list = try await service.listICloudBackups()
            backups = list
            if let current = selected, let match = list.first(where: { $0.id == current.id }) {
                selected = match
            } else {
                selected = list.first
            }
        } catch {
            backups = []
            selected = nil
            scanError = ErrorPresenter.message(for: error)
        }
    }

    @discardableResult
    public func restore() async -> Bool {
        guard let file = selected else { return false }
        restoring = true
        restoreError = nil
        defer { restoring = false }
        do {
            try await service.restoreFromICloud(file, password: password, secretKey: secretKey)
            password = ""
            secretKey = ""
            await onRestored()
            return true
        } catch {
            restoreError = ErrorPresenter.message(for: error)
            return false
        }
    }
}

/// Restores a local `.mpdb` file (used on the onboarding screen before any vault exists).
@MainActor @Observable
public final class LocalRestoreModel {
    public var file: URL?
    public var password = ""
    public var secretKey = ""
    public private(set) var restoring = false
    public private(set) var errorMessage: String?

    let service: any RestoreService
    let onRestored: @MainActor () async -> Void

    public init(service: any RestoreService, onRestored: @escaping @MainActor () async -> Void) {
        self.service = service; self.onRestored = onRestored
    }

    public var canRestore: Bool { file != nil && !password.isEmpty && !secretKey.isEmpty && !restoring }

    @discardableResult
    public func restore() async -> Bool {
        guard let url = file else { return false }
        restoring = true
        errorMessage = nil
        defer { restoring = false }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            try await service.restore(from: url, password: password, secretKey: secretKey)
            password = ""
            secretKey = ""
            await onRestored()
            return true
        } catch {
            errorMessage = ErrorPresenter.message(for: error)
            return false
        }
    }
}

#if os(iOS)
import SwiftUI
import UniformTypeIdentifiers

struct ICloudRestoreSheet: View {
    @State var model: ICloudRestoreModel
    @State private var confirmReplace = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                backupsSection
                if model.selected != nil { credentialsSection }
            }
            .mpForm()
            .navigationTitle("从 iCloud 恢复").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(model.restoring)
                }
            }
            .interactiveDismissDisabled(model.restoring)
            .confirmationDialog("本机保险库将被备份文件整库替换。确定继续？",
                                isPresented: $confirmReplace, titleVisibility: .visible) {
                Button("替换本机保险库", role: .destructive) {
                    Task { if await model.restore() { dismiss() } }
                }
            }
            .task { if !model.hasScanned { await model.scan() } }
        }
    }

    private var backupsSection: some View {
        Section {
            if model.scanning {
                HStack(spacing: Metrics.rowSpacing) {
                    ProgressView()
                    Text("正在扫描 iCloud 备份…").foregroundStyle(.secondary)
                }
            } else if let err = model.scanError {
                Text(err).foregroundStyle(.red).font(.subheadline)
            } else if model.backups.isEmpty {
                Text("在 iCloud 云盘（MasterPass）中未找到 .mpdb 备份文件。").foregroundStyle(.secondary).font(.subheadline)
            } else {
                ForEach(model.backups) { file in backupRow(file) }
            }
            Button { Task { await model.scan() } } label: {
                Label("重新扫描", systemImage: "arrow.clockwise")
            }
            .disabled(model.scanning || model.restoring)
        } header: {
            Text("iCloud 备份文件")
        } footer: {
            Text("扫描 iCloud 云盘中 MasterPass 目录下的加密备份文件；云端文件将在恢复时自动下载。")
        }
    }

    private func backupRow(_ file: ICloudBackupFile) -> some View {
        Button { model.selected = file } label: {
            HStack(spacing: Metrics.rowSpacing) {
                Image(systemName: file.isDownloaded ? "doc.fill" : "icloud.and.arrow.down")
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: Metrics.textSpacing) {
                    Text(file.displayPath).foregroundStyle(.primary).font(.body)
                    Text(subtitle(for: file)).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if model.selected?.id == file.id {
                    Image(systemName: "checkmark").foregroundStyle(.tint).fontWeight(.semibold)
                }
            }
        }
        .buttonStyle(.plain)
    }

    private func subtitle(for file: ICloudBackupFile) -> String {
        var parts: [String] = []
        if let date = file.modifiedAt { parts.append(date.formatted(date: .abbreviated, time: .shortened)) }
        if let bytes = file.bytes { parts.append(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)) }
        if !file.isDownloaded { parts.append(L("云端，恢复时自动下载")) }
        return parts.isEmpty ? L("iCloud 云盘") : parts.joined(separator: " · ")
    }

    private var credentialsSection: some View {
        Section {
            SecureField("该备份的主密码", text: $model.password)
            TextField("Secret Key", text: $model.secretKey)
                .textInputAutocapitalization(.characters).autocorrectionDisabled()
                .font(.system(.body, design: .monospaced))
            if let err = model.restoreError { Text(err).foregroundStyle(.red).font(.footnote) }
            Button(role: model.replacesExistingVault ? .destructive : nil) {
                if model.replacesExistingVault { confirmReplace = true }
                else { Task { if await model.restore() { dismiss() } } }
            } label: {
                HStack {
                    Text("下载并恢复")
                    Spacer()
                    if model.restoring { ProgressView() }
                }
            }
            .disabled(!model.canRestore)
        } header: {
            Text("验证密钥")
        } footer: {
            Text(model.replacesExistingVault
                 ? "恢复会整库替换本机保险库。恢复后自动备份暂停，确认后才会覆盖远端。"
                 : "需要该备份对应的主密码和应急恢复包中的 Secret Key。")
        }
    }
}

struct LocalRestoreSheet: View {
    @State var model: LocalRestoreModel
    @State private var picking = false
    @Environment(\.dismiss) private var dismiss

    private static let restoreTypes: [UTType] = [UTType(filenameExtension: "mpdb") ?? .data, .data]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button { picking = true } label: { Label("选择 vault.mpdb", systemImage: "doc") }
                    if let f = model.file { Text(f.lastPathComponent).font(.footnote).foregroundStyle(.secondary) }
                } header: {
                    Text("备份文件")
                }
                if model.file != nil {
                    Section {
                        SecureField("该备份的主密码", text: $model.password)
                        TextField("Secret Key", text: $model.secretKey)
                            .textInputAutocapitalization(.characters).autocorrectionDisabled()
                            .font(.system(.body, design: .monospaced))
                        if let err = model.errorMessage { Text(err).foregroundStyle(.red).font(.footnote) }
                        Button {
                            Task { if await model.restore() { dismiss() } }
                        } label: {
                            HStack {
                                Text("恢复")
                                Spacer()
                                if model.restoring { ProgressView() }
                            }
                        }
                        .disabled(!model.canRestore)
                    } header: {
                        Text("验证密钥")
                    } footer: {
                        Text("需要该备份对应的主密码和应急恢复包中的 Secret Key。")
                    }
                }
            }
            .mpForm()
            .navigationTitle("从本地备份恢复").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(model.restoring)
                }
            }
            .interactiveDismissDisabled(model.restoring)
            .fileImporter(isPresented: $picking, allowedContentTypes: Self.restoreTypes) { result in
                if case .success(let url) = result { model.file = url }
            }
        }
    }
}
#endif
