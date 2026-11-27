#if os(iOS)
import SwiftUI
import MPDomain

/// Public entry point of the UI.
public struct RootView: View {
    @State private var model: AppModel
    @Environment(\.scenePhase) private var scenePhase

    public init(environment: AppEnvironment) {
        let model = AppModel(env: environment)
        model.debuggerAttached = { SecurityMonitor.isBeingDebugged }
        _model = State(initialValue: model)
    }

    public var body: some View {
        content
            .overlay { HUDOverlay(hud: model.hud) }
            .onChange(of: model.privacyCover) { _, covered in
                if covered { PrivacyShield.shared.show() } else { PrivacyShield.shared.hide() }
            }
            .preferredColorScheme(colorScheme)
            .task { await model.start() }
            .onChange(of: scenePhase) { _, phase in
                switch phase {
                case .active: Task { await model.sceneBecameActive() }
                case .inactive: model.sceneBecameInactive()
                case .background: Task { await model.sceneEnteredBackground() }
                @unknown default: break
                }
            }
            .background { ActivityObserver { model.touch() }.frame(width: 0, height: 0) }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
                Task { await model.memoryWarning() }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in
                Task { await model.protectedDataWillBecomeUnavailable() }
            }
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .loading: ProgressView()
        case .onboarding: OnboardingView(model: model)
        case .locked: LockView(model: model)
        case .unlocked:
            if let ctx = model.context {
                MainTabView(ctx: ctx)
                    .sheet(item: $model.pendingKit) { RecoveryKitView(kit: $0) }
            }
        }
    }

    private var colorScheme: ColorScheme? {
        switch model.context?.settings.appearance {
        case .light: .light
        case .dark: .dark
        default: nil
        }
    }
}

struct LockView: View {
    let model: AppModel
    @State private var password = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: Metrics.sectionSpacing) {
            Spacer()
            BrandHeader(title: "MasterPass", message: "输入主密码以解锁")
            SecureField("主密码", text: $password)
                .textContentType(.password)
                .focused($focused)
                .submitLabel(.go)
                .onSubmit(submit)
                .padding()
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .padding(.horizontal, Metrics.screenMargin)
            if let message = model.unlockMessage {
                Text(message).font(.footnote).foregroundStyle(.red).multilineTextAlignment(.center)
            }
            Button(action: submit) {
                Group { if model.busy { ProgressView() } else { Text("解锁") } }.frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent).controlSize(.large).tint(BrandTheme.accent)
            .padding(.horizontal, Metrics.screenMargin)
            .disabled(password.isEmpty || model.busy)
            if model.biometricsAvailable {
                Button { Task { await model.unlockWithBiometrics() } } label: {
                    Label("使用 Face ID 解锁", systemImage: "faceid")
                }
                .tint(BrandTheme.accent)
            }
            Spacer(); Spacer()
        }
        .frame(maxWidth: .infinity)
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .task {
            if model.biometricsAvailable { await model.lockScreenAppeared() }
            if model.phase == .locked && !model.biometricsAvailable { focused = true }
        }
    }

    /// Clears the field immediately, also when the password is wrong (TECH §5.4): the bound
    /// `String` must not keep the master password around after it was handed to the KDF.
    private func submit() {
        let pw = password
        password = ""
        Task { await model.unlock(password: pw) }
    }
}

struct OnboardingView: View {
    let model: AppModel
    @State private var password = ""
    @State private var confirm = ""
    @State private var askICloudNetwork = false
    @State private var showICloudRestore = false
    @State private var showLocalRestore = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    BrandHeader(title: "欢迎使用 MasterPass",
                                message: "完全离线的密码管理器。数据只存储在本机，并用主密码和 Secret Key 加密。")
                        .frame(maxWidth: .infinity)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets())
                }
                Section {
                    SecureField("主密码（至少 8 个字符）", text: $password).textContentType(.newPassword)
                    SecureField("再次输入主密码", text: $confirm).textContentType(.newPassword)
                } header: { Text("设置主密码") } footer: {
                    Text("主密码无法找回。请牢记，并妥善保存稍后显示的应急恢复包。")
                }
                if let message = model.unlockMessage {
                    Section { Text(message).foregroundStyle(.red) }
                }
                Section {
                    Button {
                        Task { await model.createVault(password: password, confirm: confirm) }
                    } label: {
                        Group { if model.busy { ProgressView() } else { Text("创建保险库").bold() } }
                            .frame(maxWidth: .infinity)
                    }
                    .tint(BrandTheme.accent)
                    .disabled(password.isEmpty || model.busy)
                }
                Section {
                    Button { askICloudNetwork = true } label: {
                        Label("从 iCloud 恢复", systemImage: "icloud.and.arrow.down")
                    }
                    Button { showLocalRestore = true } label: {
                        Label("从本地备份文件恢复", systemImage: "doc")
                    }
                } header: {
                    Text("已有备份？")
                } footer: {
                    Text("如果你此前通过 iCloud 云盘或手动导出备份过 vault.mpdb，可以直接恢复，无需新建保险库。")
                }
            }
            .mpForm()
            .navigationTitle("创建保险库")
            .alert("即将开启网络权限", isPresented: $askICloudNetwork) {
                Button("取消", role: .cancel) {}
                Button("继续并允许联网") {
                    Task {
                        try? await Task.sleep(for: .milliseconds(350))
                        showICloudRestore = true
                    }
                }
            } message: {
                Text("MasterPass 默认完全离线，从未请求网络权限。继续操作将访问 iCloud 云盘以扫描并下载加密的 vault.mpdb 备份文件。")
            }
            .sheet(isPresented: $showICloudRestore) {
                ICloudRestoreSheet(model: ICloudRestoreModel(
                    service: model.env.services.restore, replacesExistingVault: false
                ) { await model.didRestoreVault() })
            }
            .sheet(isPresented: $showLocalRestore) {
                LocalRestoreSheet(model: LocalRestoreModel(
                    service: model.env.services.restore
                ) { await model.didRestoreVault() })
            }
        }
    }
}

/// Shows the Secret Key and recovery code once (F-6).
struct RecoveryKitView: View {
    let kit: RecoveryKitDisplay
    @Environment(\.dismiss) private var dismiss
    @State private var saved = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("请抄写或打印以下信息并离线保存。更换设备或从备份恢复时需要 Secret Key；忘记主密码时可用恢复码解锁。")
                        .font(.subheadline)
                }
                Section("Secret Key") {
                    Text(kit.secretKey).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                }
                Section("恢复码") {
                    Text(kit.recoveryCode).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                }
                Section {
                    Toggle("我已妥善保存", isOn: $saved)
                }
            }
            .mpForm()
            .captureShield()
            .navigationTitle("应急恢复包").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() }.disabled(!saved) }
            }
            .interactiveDismissDisabled(!saved)
        }
    }
}

struct MainTabView: View {
    let ctx: VaultContext

    var body: some View {
        TabView {
            LoginsTab(ctx: ctx).tabItem { Label("密码", systemImage: "key.fill") }
            OTPTab(ctx: ctx).tabItem { Label("验证码", systemImage: "clock.badge.checkmark") }
            WalletsTab(ctx: ctx).tabItem { Label("钱包", systemImage: "wallet.bifold") }
            NotesTab(ctx: ctx).tabItem { Label("笔记", systemImage: "note.text") }
            SettingsTab(ctx: ctx).tabItem { Label("设置", systemImage: "gearshape") }
        }
    }
}
#endif
