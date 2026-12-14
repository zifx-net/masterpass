#if os(iOS)
import SwiftUI
import UniformTypeIdentifiers
import MPDomain

struct RecoveryKitSettingsView: View {
    @State var model: RecoveryKitModel
    @State private var askRevealPassword = false
    @State private var revealPassword = ""
    @State private var askRegeneratePassword = false
    @State private var regeneratePassword = ""

    var body: some View {
        Form {
            Section {
                Text("应急恢复包包含 Secret Key 和恢复码。更换设备或从备份恢复时需要 Secret Key；忘记主密码时可用恢复码解锁。")
                    .font(.subheadline)
            }
            Section("Secret Key") {
                if let sk = model.secretKey {
                    BlurredSecret(text: sk)
                    Button { model.ctx.copy(sk, label: "Secret Key") } label: {
                        Label("拷贝 Secret Key", systemImage: "doc.on.doc")
                    }
                } else {
                    Button("输入主密码以显示") { askRevealPassword = true }
                }
            }
            Section {
                Button("重新生成应急恢复包", role: .destructive) { askRegeneratePassword = true }
            } footer: { Text("重新生成后，旧的 Secret Key 和恢复码立即失效。") }
        }
        .mpForm()
        .captureShield()
        .subpage("应急恢复包")
        .alert("输入主密码以查看 Secret Key", isPresented: $askRevealPassword) {
            SecureField("主密码", text: $revealPassword)
            Button("取消", role: .cancel) { revealPassword = "" }
            Button("显示") { let p = revealPassword; revealPassword = ""; Task { _ = await model.reveal(password: p) } }
        }
        .alert("输入主密码", isPresented: $askRegeneratePassword) {
            SecureField("主密码", text: $regeneratePassword)
            Button("取消", role: .cancel) { regeneratePassword = "" }
            Button("重新生成", role: .destructive) { let p = regeneratePassword; regeneratePassword = ""; Task { await model.regenerate(password: p) } }
        }
        .sheet(item: Binding(get: { model.newKit }, set: { if $0 == nil { model.dismissKit() } })) {
            RecoveryKitView(kit: $0) { text, label in model.ctx.copy(text, label: label) }
                .sheetHUD(model.ctx.hud)
        }
    }
}

struct ChangePasswordView: View {
    @State var model: ChangePasswordModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            Section { SecureField("当前主密码", text: $model.old).textContentType(.password) }
            Section {
                SecureField("新主密码（至少 8 个字符）", text: $model.new).textContentType(.newPassword)
                SecureField("再次输入新主密码", text: $model.confirm).textContentType(.newPassword)
            } footer: { Text("只会重新包裹保险库密钥，不会重新加密所有项目。") }
            if let e = model.errorMessage { Section { Text(e).foregroundStyle(.red) } }
            Section {
                Button { Task { if await model.submit() { dismiss() } } } label: {
                    HStack { Text("更改主密码"); Spacer(); if model.busy { ProgressView() } }
                }
                .disabled(!model.canSubmit)
            }
        }
        .mpForm()
        .subpage("更改主密码")
    }
}

struct ImportDataView: View {
    @State var model: ImportDataModel
    @State private var importing = false
    @State private var pickingRestore = false
    @State private var confirmRestore = false

    private static let importTypes: [UTType] = [
        UTType(filenameExtension: "1pux") ?? .data, .json, .commaSeparatedText, .data,
    ]
    private static let restoreTypes: [UTType] = [UTType(filenameExtension: "mpdb") ?? .data, .data]

    var body: some View {
        Form {
            Section {
                Button { importing = true } label: { Label("从其他应用导入", systemImage: "square.and.arrow.down") }
                if let s = model.summary { Text("新增 \(s.inserted) 项，合并 \(s.updated) 项。请删除源文件。").font(.footnote) }
            } footer: {
                Text("支持 1Password（.1pux）、Bitwarden（.json）、Chrome / Edge / Apple 密码（.csv）。在本机解析，按“网址+用户名”去重合并。")
            }
            Section {
                Button { model.requestICloudRestore() } label: { Label("从 iCloud 恢复", systemImage: "icloud.and.arrow.down") }
                Button { pickingRestore = true } label: { Label("选择 vault.mpdb", systemImage: "doc") }
                if let f = model.restoreFile {
                    Text(f.lastPathComponent).font(.footnote)
                    SecureField("该备份的主密码", text: $model.restorePassword)
                    TextField("Secret Key", text: $model.restoreSecretKey)
                        .textInputAutocapitalization(.characters).autocorrectionDisabled().font(.system(.body, design: .monospaced))
                    Button("恢复", role: .destructive) { confirmRestore = true }.disabled(!model.canRestore)
                }
                if let e = model.restoreError { Text(e).foregroundStyle(.red) }
            } header: { Text("从备份恢复") } footer: {
                Text("恢复会整库替换本机保险库。恢复后自动备份暂停，确认后才会覆盖远端。")
            }
            if model.busy { Section { ProgressView() } }
        }
        .mpForm()
        .subpage("导入")
        .fileImporter(isPresented: $importing, allowedContentTypes: Self.importTypes) { result in
            if case .success(let url) = result { Task { await model.importFile(url) } }
        }
        .background(EmptyView().fileImporter(isPresented: $pickingRestore, allowedContentTypes: Self.restoreTypes) { result in
            if case .success(let url) = result { model.restoreFile = url }
        })
        .alert("即将开启网络权限", isPresented: $model.showICloudNetworkWarning) {
            Button("取消", role: .cancel) {}
            Button("继续并允许联网") {
                Task {
                    try? await Task.sleep(for: .milliseconds(350))
                    model.confirmICloudNetworkAccess()
                }
            }
        } message: {
            Text("MasterPass 默认完全离线，从未请求网络权限。继续操作将访问 iCloud 云盘以扫描并下载加密的 vault.mpdb 备份文件。")
        }
        .sheet(isPresented: $model.showICloudRestore) {
            ICloudRestoreSheet(model: ICloudRestoreModel(
                service: model.ctx.env.services.restore, replacesExistingVault: true
            ) { await model.didRestoreFromICloud() })
        }
        .confirmationDialog("本机保险库将被备份文件整库替换。确定继续？", isPresented: $confirmRestore, titleVisibility: .visible) {
            Button("替换本机保险库", role: .destructive) { Task { await model.restore() } }
        }
    }
}
#endif
