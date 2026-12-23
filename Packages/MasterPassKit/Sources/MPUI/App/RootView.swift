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
        model.canPromptBiometrics = {
            UIApplication.shared.applicationState == .active && UIApplication.shared.isProtectedDataAvailable
        }
        model.insertIntoActiveInput = { ActiveTextInput.insert($0) }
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
            .background { KeyboardDismissObserver().frame(width: 0, height: 0) }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
                model.sceneBecameInactive()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
                Task { await model.memoryWarning() }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in
                Task { await model.protectedDataWillBecomeUnavailable() }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in
                Task { await model.protectedDataDidBecomeAvailable() }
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
                    .sheet(item: $model.pendingKit) { kit in
                        RecoveryKitView(kit: kit) { text, label in ctx.copy(text, label: label) }
                            .sheetHUD(ctx.hud)
                    }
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
    @State private var showRecoverySheet = false
    @FocusState private var focused: Bool

    var body: some View {
        HingeSplitContainer {
            VStack {
                Spacer(minLength: 16)
                BrandHeader(title: "MasterPass", message: "输入主密码以解锁")
                    .frame(maxWidth: 420)
                    .padding(.horizontal, Metrics.screenMargin)
                Spacer(minLength: 16)
            }
        } secondary: {
            ScrollView {
                VStack(spacing: Metrics.sectionSpacing) {
                    unlockControls
                }
                .frame(maxWidth: 420)
                .padding(.horizontal, Metrics.screenMargin)
                .padding(.vertical, Metrics.sectionSpacing)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
        } flat: {
            GeometryReader { proxy in
                ScrollView {
                    VStack(spacing: Metrics.sectionSpacing) {
                        Spacer(minLength: 24)
                        BrandHeader(title: "MasterPass", message: "输入主密码以解锁")
                        unlockControls
                        Spacer(minLength: 24)
                    }
                    .frame(maxWidth: 420)
                    .padding(.horizontal, Metrics.screenMargin)
                    .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollDismissesKeyboard(.interactively)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .sheet(isPresented: $showRecoverySheet) {
            RecoveryCodeUnlockSheet(model: model)
        }
        .task {
            if model.biometricsAvailable { await model.lockScreenAppeared() }
            if model.phase == .locked && !model.biometricsAvailable { focused = true }
        }
    }

    @ViewBuilder private var unlockControls: some View {
        SecureField("主密码", text: $password)
            .textContentType(.password)
            .focused($focused)
            .submitLabel(.go)
            .onSubmit(submit)
            .padding()
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        if let message = model.unlockMessage {
            Text(message).font(.footnote).foregroundStyle(.red).multilineTextAlignment(.center)
        }
        Button(action: submit) {
            Group { if model.busy { ProgressView() } else { Text("解锁") } }.frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent).controlSize(.large).tint(BrandTheme.accent)
        .disabled(password.isEmpty || model.busy)
        if model.biometricsAvailable {
            Button { Task { await model.unlockWithBiometrics() } } label: {
                Label("使用 Face ID 解锁", systemImage: "faceid")
            }
            .tint(BrandTheme.accent)
        }
        Button("使用恢复码解锁") { showRecoverySheet = true }
            .font(.footnote)
            .foregroundStyle(.secondary)
    }

    /// Clears the field immediately, also when the password is wrong (TECH §5.4): the bound
    /// `String` must not keep the master password around after it was handed to the KDF.
    private func submit() {
        let pw = password
        password = ""
        Task { await model.unlock(password: pw) }
    }
}

struct RecoveryCodeUnlockSheet: View {
    let model: AppModel
    @State private var code = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("XXXX-XXXX-XXXX-XXXX-XXXX-XXXX", text: $code)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .font(.system(.body, design: .monospaced))
                } header: {
                    Text("恢复码")
                } footer: {
                    Text("输入应急恢复包上的恢复码即可解锁保险库，无需主密码或 Secret Key。")
                }
                if let message = model.unlockMessage {
                    Section { Text(message).font(.footnote).foregroundStyle(.red) }
                }
                Section {
                    Button { submit() } label: {
                        HStack { Text("使用恢复码解锁"); Spacer(); if model.busy { ProgressView() } }
                    }
                    .disabled(code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.busy)
                }
            }
            .mpForm()
            .captureShield()
            .navigationTitle("使用恢复码解锁").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { code = ""; dismiss() }.disabled(model.busy)
                }
            }
        }
        .adaptiveMediumSheet()
    }

    private func submit() {
        let entered = code
        code = ""
        Task { if await model.unlock(recoveryCode: entered) { dismiss() } }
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
                        let pw = password
                        let cf = confirm
                        password = ""
                        confirm = ""
                        Task { await model.createVault(password: pw, confirm: cf) }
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
                if let privacyURL = BuildProvenance.privacyPolicyURL() {
                    Section {
                        Link(destination: privacyURL) {
                            HStack(spacing: 4) {
                                Text("隐私政策")
                                Image(systemName: "arrow.up.right.square")
                                    .font(.caption)
                            }
                            .font(.footnote)
                            .frame(maxWidth: .infinity)
                        }
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets())
                    }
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
/// Disables free text selection so copying always flows through `SystemClipboard` (`localOnly` + expiration).
struct RecoveryKitView: View {
    let kit: RecoveryKitDisplay
    var onCopy: (String, String) -> Void = { _, _ in }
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
                    Text(kit.secretKey).font(.system(.body, design: .monospaced)).textSelection(.disabled)
                    Button { onCopy(kit.secretKey, "Secret Key") } label: {
                        Label("拷贝 Secret Key", systemImage: "doc.on.doc")
                    }
                }
                Section("恢复码") {
                    Text(kit.recoveryCode).font(.system(.body, design: .monospaced)).textSelection(.disabled)
                    Button { onCopy(kit.recoveryCode, L("恢复码")) } label: {
                        Label("拷贝恢复码", systemImage: "doc.on.doc")
                    }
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

    private var isTabBarVisible: Bool {
        switch ctx.navigation.selectedTab {
        case .logins: ctx.navigation.loginsPath.isEmpty
        case .otp: ctx.navigation.otpPath.isEmpty
        case .wallets: ctx.navigation.walletsPath.isEmpty
        case .notes: ctx.navigation.notesPath.isEmpty
        case .settings: ctx.navigation.settingsPath.isEmpty
        }
    }

    var body: some View {
        @Bindable var ocrBuffer = ctx.ocrBuffer
        tabs
            .adaptiveTabOCRBufferOverlay(ctx: ctx, tabBarVisible: isTabBarVisible)
            .sheet(isPresented: $ocrBuffer.isPresentingCapture) {
                OCRCaptureSheet(ctx: ctx)
            }
    }

    @ViewBuilder private var tabs: some View {
        @Bindable var nav = ctx.navigation
        if #available(iOS 18.0, *) {
            TabView(selection: $nav.selectedTab) {
                if ctx.isTabEnabled(.logins) {
                    Tab("密码", systemImage: "key.fill", value: AppTab.logins) {
                        LoginsTab(ctx: ctx)
                    }
                }
                if ctx.isTabEnabled(.otp) {
                    Tab("验证码", systemImage: "clock.badge.checkmark", value: AppTab.otp) {
                        OTPTab(ctx: ctx)
                    }
                }
                if ctx.isTabEnabled(.wallets) {
                    Tab("钱包", systemImage: "wallet.bifold", value: AppTab.wallets) {
                        WalletsTab(ctx: ctx)
                    }
                }
                if ctx.isTabEnabled(.notes) {
                    Tab("笔记", systemImage: "note.text", value: AppTab.notes) {
                        NotesTab(ctx: ctx)
                    }
                }
                Tab("设置", systemImage: "gearshape", value: AppTab.settings) {
                    SettingsTab(ctx: ctx)
                }
            }
            .tabViewStyle(.sidebarAdaptable)
        } else {
            TabView(selection: $nav.selectedTab) {
                if ctx.isTabEnabled(.logins) {
                    LoginsTab(ctx: ctx)
                        .tag(AppTab.logins)
                        .tabItem { Label("密码", systemImage: "key.fill") }
                }
                if ctx.isTabEnabled(.otp) {
                    OTPTab(ctx: ctx)
                        .tag(AppTab.otp)
                        .tabItem { Label("验证码", systemImage: "clock.badge.checkmark") }
                }
                if ctx.isTabEnabled(.wallets) {
                    WalletsTab(ctx: ctx)
                        .tag(AppTab.wallets)
                        .tabItem { Label("钱包", systemImage: "wallet.bifold") }
                }
                if ctx.isTabEnabled(.notes) {
                    NotesTab(ctx: ctx)
                        .tag(AppTab.notes)
                        .tabItem { Label("笔记", systemImage: "note.text") }
                }
                SettingsTab(ctx: ctx)
                    .tag(AppTab.settings)
                    .tabItem { Label("设置", systemImage: "gearshape") }
            }
        }
    }
}
#endif
