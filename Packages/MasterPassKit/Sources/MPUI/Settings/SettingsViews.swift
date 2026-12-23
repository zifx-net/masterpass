#if os(iOS)
import SwiftUI
import MPApplication
import MPDomain

struct SettingsTab: View {
    let ctx: VaultContext
    @State private var model: SettingsModel
    @State private var faceIDPassword = ""
    @State private var askFaceIDPassword = false
    @State private var exportPassword = ""
    @State private var askExportPassword = false
    @State private var wipeConfirm = false
    @State private var language = AppLanguage.current()
    @State private var languageRestart = false
    @State private var columnVisibility: NavigationSplitViewVisibility = .all

    init(ctx: VaultContext) {
        self.ctx = ctx
        let settingsModel = SettingsModel(ctx: ctx)
        settingsModel.router.path = ctx.navigation.settingsPath
        _model = State(initialValue: settingsModel)
    }

    var body: some View {
        @Bindable var router = model.router
        NavigationSplitView(columnVisibility: $columnVisibility) {
            List(selection: $router.primaryRoute) {
                Section {
                    NavigationLink(value: SettingsRoute.backup) {
                        SettingsLabel("远程备份", systemImage: "externaldrive.connected.to.line.below", color: .blue)
                    }
                }
                toolsSection
                securitySection
                generalSection
                dataSection
                Section {
                    Button { Task { await model.lockNow() } } label: {
                        SettingsLabel("立即锁定", systemImage: "lock.fill", color: .gray)
                    }
                    .foregroundStyle(.primary)
                    Button("抹掉本机数据", role: .destructive) { wipeConfirm = true }
                } footer: { Text("抹掉会删除本机保险库和钥匙串条目，远程备份不受影响。") }
            }
            .mpList()
            .tabRoot("设置", tabBarVisible: model.router.path.isEmpty)
        } detail: {
            NavigationStack(path: $router.detailPath) {
                detailRoot
                    .navigationDestination(for: SettingsRoute.self) { destination($0) }
            }
        }
        .navigationSplitViewStyle(.balanced)
        .compactTabBarVisibility(model.router.path.isEmpty)
        .onChange(of: model.router.path) { _, path in ctx.navigation.setSettingsPath(path) }
        .alert("输入主密码以开启 Face ID", isPresented: $askFaceIDPassword) {
            SecureField("主密码", text: $faceIDPassword)
            Button("取消", role: .cancel) { faceIDPassword = "" }
            Button("开启") { let p = faceIDPassword; faceIDPassword = ""; Task { _ = await model.setFaceID(true, password: p) } }
        }
        .alert("输入主密码以导出数据库", isPresented: $askExportPassword) {
            SecureField("主密码", text: $exportPassword)
            Button("取消", role: .cancel) { exportPassword = "" }
            Button("导出") { let p = exportPassword; exportPassword = ""; Task { _ = await model.exportDatabase(password: p) } }
        }
        .sheet(isPresented: $wipeConfirm) {
            TypeToConfirm(prompt: "输入“抹掉”以确认删除本机所有数据。此操作无法撤销。", expected: L("抹掉"), actionTitle: "抹掉本机数据") {
                Task { await model.wipe(confirmation: L("抹掉")) }
            }
        }
        .sheet(isPresented: Binding(get: { model.exportURL != nil }, set: { if !$0 { model.clearExport() } })) {
            if let url = model.exportURL { ExportSheet(url: url) }
        }
    }

    private var toolsSection: some View {
        Section {
            NavigationLink(value: SettingsRoute.generator) { SettingsLabel("密码生成器", systemImage: "dice.fill", color: .indigo) }
            NavigationLink(value: SettingsRoute.archive) { SettingsLabel("归档", systemImage: "archivebox.fill", color: .brown) }
            NavigationLink(value: SettingsRoute.trash) { SettingsLabel("最近删除", systemImage: "trash.fill", color: .gray) }
        }
    }

    private var securitySection: some View {
        Section {
            if model.biometricsAvailable {
                Toggle(isOn: Binding(get: { model.settings.faceIDEnabled }, set: { on in
                    if on { askFaceIDPassword = true } else { Task { _ = await model.setFaceID(false, password: nil) } }
                })) { SettingsLabel("Face ID 解锁", systemImage: "faceid", color: .green) }
            }
            Picker(selection: binding(\.autoLock)) {
                Text("立即").tag(AutoLockInterval.immediately)
                Text("1 分钟").tag(AutoLockInterval.oneMinute)
                Text("5 分钟").tag(AutoLockInterval.fiveMinutes)
                Text("15 分钟").tag(AutoLockInterval.fifteenMinutes)
                Text("1 小时").tag(AutoLockInterval.oneHour)
            } label: { SettingsLabel("自动锁定", systemImage: "timer", color: .red) }
            Toggle(isOn: binding(\.lockOnBackground)) {
                SettingsLabel("离开 App 时立即锁定", systemImage: "lock.fill", color: .blue)
            }
            Picker(selection: binding(\.clipboardClear)) {
                Text("30 秒").tag(ClipboardClear.thirtySeconds)
                Text("1 分钟").tag(ClipboardClear.oneMinute)
                Text("2 分钟").tag(ClipboardClear.twoMinutes)
                Text("永不").tag(ClipboardClear.never)
            } label: { SettingsLabel("清除剪贴板", systemImage: "doc.on.clipboard.fill", color: .orange) }
            NavigationLink(value: SettingsRoute.changePassword) { SettingsLabel("更改主密码", systemImage: "key.fill", color: .gray) }
            NavigationLink(value: SettingsRoute.recoveryKit) { SettingsLabel("应急恢复包", systemImage: "doc.text.fill", color: .teal) }
        } header: { Text("安全") } footer: {
            Text("拷贝的内容仅在本机可用，不会通过通用剪贴板传到其他设备。")
        }
    }

    private var generalSection: some View {
        Section {
            NavigationLink(value: SettingsRoute.tabs) {
                HStack {
                    SettingsLabel("菜单显示", systemImage: "square.grid.2x2.fill", color: .purple)
                    Spacer()
                    Text("\(model.visibleTabCount)/5")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            Picker(selection: binding(\.listSort)) {
                Text("按名称").tag(ItemSortOrder.name)
                Text("按修改时间").tag(ItemSortOrder.updatedAt)
            } label: { SettingsLabel("排序方式", systemImage: "arrow.up.arrow.down", color: .teal) }
            Picker(selection: binding(\.appearance)) {
                Text("跟随系统").tag(Appearance.system)
                Text("浅色").tag(Appearance.light)
                Text("深色").tag(Appearance.dark)
            } label: { SettingsLabel("外观", systemImage: "moon.fill", color: .indigo) }
            Picker(selection: Binding(get: { language }, set: { new in
                if AppLanguage.set(new) { languageRestart = true }
                language = new
            })) {
                ForEach(AppLanguage.allCases) { Text(verbatim: $0.nativeName).tag($0) }
            } label: { SettingsLabel("语言", systemImage: "globe", color: .blue) }
            NavigationLink(value: SettingsRoute.about) {
                SettingsLabel("关于", systemImage: "info.circle.fill", color: .gray)
            }
        } header: { Text("通用") } footer: {
            if languageRestart { Text("重新打开 App 后生效。") }
        }
    }

    private var dataSection: some View {
        Section("数据") {
            NavigationLink(value: SettingsRoute.importData) {
                SettingsLabel("导入 / 从备份恢复", systemImage: "square.and.arrow.down.fill", color: .green)
            }
            Button {
                askExportPassword = true
            } label: {
                HStack {
                    SettingsLabel("导出加密数据库", systemImage: "square.and.arrow.up.fill", color: .blue)
                    Spacer()
                    if model.exporting { ProgressView() }
                }
            }
            .foregroundStyle(.primary)
        }
    }

    private func binding<T>(_ key: WritableKeyPath<AppSettings, T>) -> Binding<T> {
        Binding(get: { model.settings[keyPath: key] }, set: { v in Task { await model.update { $0[keyPath: key] = v } } })
    }

    @ViewBuilder private var detailRoot: some View {
        if let route = model.router.primaryRoute {
            destination(route)
                .id(route)
        } else {
            DetailPlaceholder(title: "设置", systemImage: "gearshape", description: "从左侧选择一项查看详情")
        }
    }

    @ViewBuilder private func destination(_ route: SettingsRoute) -> some View {
        switch route {
        case .generator: GeneratorSettingsView(ctx: ctx)
        case .archive: ArchiveView(model: ArchiveModel(ctx: ctx), router: model.router)
        case .trash: TrashView(model: TrashModel(ctx: ctx))
        case .backup: BackupView(model: BackupModel(ctx: ctx))
        case .recoveryKit: RecoveryKitSettingsView(model: RecoveryKitModel(ctx: ctx))
        case .changePassword: ChangePasswordView(model: ChangePasswordModel(ctx: ctx))
        case .importData: ImportDataView(model: ImportDataModel(ctx: ctx))
        case .tabs: TabMenuSettingsView(model: model)
        case .about: AboutView(ctx: ctx)
        case .item(let id): GenericItemDestination(ctx: ctx, id: id)
        }
    }
}

struct TabMenuSettingsView: View {
    let model: SettingsModel

    var body: some View {
        Form {
            Section {
                ForEach(FeatureTab.allCases) { tab in
                    let isOn = model.isTabEnabled(tab)
                    Toggle(isOn: Binding(
                        get: { model.isTabEnabled(tab) },
                        set: { enabled in Task { await model.setTab(tab, enabled: enabled) } }
                    )) {
                        tabLabel(tab)
                    }
                    .disabled(isOn && !model.canDisable(tab))
                }
            } footer: {
                Text("至少保留 3 个菜单（“设置”始终显示）。关闭菜单不会删除任何数据，随时可重新开启。")
            }
            Section {
                HStack {
                    SettingsLabel("设置", systemImage: "gearshape", color: .gray)
                    Spacer()
                    Text("始终显示")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .mpForm()
        .subpage("菜单显示")
    }

    private func tabLabel(_ tab: FeatureTab) -> some View {
        switch tab {
        case .logins: SettingsLabel("密码", systemImage: "key.fill", color: .blue)
        case .otp: SettingsLabel("验证码", systemImage: "clock.badge.checkmark", color: .orange)
        case .wallets: SettingsLabel("钱包", systemImage: "wallet.bifold", color: .green)
        case .notes: SettingsLabel("笔记", systemImage: "note.text", color: .yellow)
        }
    }
}

struct ExportSheet: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    Image(systemName: "externaldrive.badge.checkmark").font(.system(size: 56)).foregroundStyle(.tint)
                    Text("备份文件已就绪").font(.headline)
                    Text(url.lastPathComponent).font(.system(.subheadline, design: .monospaced)).foregroundStyle(.secondary)
                    Text("这是与远程备份相同的加密文件。恢复时需要主密码和 Secret Key。")
                        .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    ShareLink(item: url) { Label("存储到“文件”或分享", systemImage: "square.and.arrow.up") }
                        .buttonStyle(.borderedProminent)
                }
                .padding()
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            .navigationTitle("导出加密数据库").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
        .adaptiveMediumSheet()
    }
}

struct GeneratorSettingsView: View {
    let ctx: VaultContext
    @State private var rules: GeneratorRules
    @State private var sample = ""

    init(ctx: VaultContext) {
        self.ctx = ctx
        _rules = State(initialValue: ctx.settings.generator)
    }

    var body: some View {
        VStack(spacing: 0) {
            Text(sample).font(.system(.body, design: .monospaced)).padding().frame(maxWidth: .infinity)
                .background(.thinMaterial)
            GeneratorRulesForm(rules: $rules)
        }
        .subpage("密码生成器")
        .onAppear { sample = ctx.env.services.generator.generate(rules) }
        .onChange(of: rules) { _, r in
            sample = ctx.env.services.generator.generate(r)
            Task { await ctx.updateSettings { $0.generator = r } }
        }
    }
}

struct ArchiveView: View {
    @State var model: ArchiveModel
    let router: Router<SettingsRoute, NoSheet>
    @State private var cascadeAsk: ItemRow?

    var body: some View {
        List {
            ForEach(model.groups, id: \.kind) { group in
                Section(ItemRow.label(group.kind)) {
                    ForEach(group.rows) { row in
                        NavigationLink(value: SettingsRoute.item(row.id)) { ItemRowView(row: row) }
                            .swipeActions {
                                Button { request(row) } label: { Label("移出归档", systemImage: "tray.and.arrow.up") }.tint(.indigo)
                            }
                            .contextMenu { Button { request(row) } label: { Label("移出归档", systemImage: "tray.and.arrow.up") } }
                    }
                }
            }
        }
        .mpList()
        .emptyState(model.isEmpty, "没有归档项目", systemImage: "archivebox", hint: nil)
        .subpage("归档")
        .confirmationDialog("此密码关联了验证码", isPresented: Binding(get: { cascadeAsk != nil }, set: { if !$0 { cascadeAsk = nil } }),
                            titleVisibility: .visible, presenting: cascadeAsk) { row in
            Button("取消归档密码和验证码") { Task { await model.unarchive(row.id, cascade: .includeLinkedTOTP) } }
            Button("仅取消归档密码") { Task { await model.unarchive(row.id, cascade: .itemOnly) } }
        }
        .task { await model.load() }
        .onChange(of: router.path) { _, _ in Task { await model.load() } }
    }

    private func request(_ row: ItemRow) {
        if row.hasLinkedTOTP { cascadeAsk = row } else { Task { await model.unarchive(row.id, cascade: .itemOnly) } }
    }
}

struct TrashView: View {
    @State var model: TrashModel
    @State private var deleteAsk: ItemID?
    @State private var emptyAsk = false

    var body: some View {
        List(model.rows) { row in
            HStack(spacing: Metrics.rowSpacing) {
                ItemRowView(row: row, showKind: true)
                Text("\(model.daysRemaining(row)) 天").font(.subheadline).foregroundStyle(.secondary)
            }
            .swipeActions(edge: .trailing) {
                Button(role: .destructive) { deleteAsk = row.id } label: { Label("立即删除", systemImage: "trash") }
                Button { Task { await model.restore(row.id) } } label: { Label("恢复", systemImage: "arrow.uturn.backward") }.tint(.blue)
            }
            .contextMenu {
                Button { Task { await model.restore(row.id) } } label: { Label("恢复", systemImage: "arrow.uturn.backward") }
                Button(role: .destructive) { deleteAsk = row.id } label: { Label("立即删除", systemImage: "trash") }
            }
        }
        .mpList()
        .emptyState(model.rows.isEmpty, "没有最近删除的项目", systemImage: "trash", hint: nil)
        .subpage("最近删除")
        .toolbar {
            if !model.rows.isEmpty { ToolbarItem(placement: .primaryAction) { Button("全部删除") { emptyAsk = true } } }
        }
        .confirmationDialog("此操作无法撤销", isPresented: Binding(get: { deleteAsk != nil }, set: { if !$0 { deleteAsk = nil } }),
                            titleVisibility: .visible, presenting: deleteAsk) { id in
            Button("立即删除", role: .destructive) { Task { await model.deleteNow(id) } }
        }
        .confirmationDialog("永久删除所有项目？此操作无法撤销", isPresented: $emptyAsk, titleVisibility: .visible) {
            Button("全部删除", role: .destructive) { Task { await model.emptyAll() } }
        }
        .task { await model.load() }
    }
}
#endif
