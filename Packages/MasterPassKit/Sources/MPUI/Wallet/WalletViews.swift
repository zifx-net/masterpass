#if os(iOS)
import SwiftUI
import MPDomain

struct WalletsTab: View {
    let ctx: VaultContext
    @State private var model: WalletListModel
    @State private var search: GlobalSearchModel
    @State private var loadedRevision = -1
    @State private var columnVisibility: NavigationSplitViewVisibility = .all

    init(ctx: VaultContext) {
        self.ctx = ctx
        let listModel = WalletListModel(ctx: ctx)
        listModel.router.path = ctx.navigation.walletsPath
        _model = State(initialValue: listModel)
        _search = State(initialValue: GlobalSearchModel(ctx: ctx))
    }

    var body: some View {
        @Bindable var router = model.router
        NavigationSplitView(columnVisibility: $columnVisibility) {
            SearchableTabContent(search: search, selection: $router.primaryRoute, destination: { row in
                row.kind == .wallet ? WalletRoute.detail(row.id) : WalletRoute.item(row.id)
            }) { list }
                .globalSearch(search)
                .tabRoot("钱包", tabBarVisible: model.router.path.isEmpty) { ctx.ocrBuffer.isPresentingCapture = true }
                .floatingMenu("添加钱包") {
                    Button { model.router.present(.create) } label: { Label("创建钱包", systemImage: "plus") }
                    Button { model.router.present(.importMnemonic) } label: { Label("导入助记词", systemImage: "text.word.spacing") }
                    Button { model.router.present(.importKey) } label: { Label("导入私钥", systemImage: "key") }
                    Button { model.router.present(.watch) } label: { Label("观察地址", systemImage: "eye") }
                }
        } detail: {
            NavigationStack(path: $router.detailPath) {
                detailRoot
                    .navigationDestination(for: WalletRoute.self) { route in
                        switch route {
                        case .detail(let id): WalletDetailView(model: WalletDetailModel(id: id, ctx: ctx))
                        case .account(let id, let acc): AccountDetailView(model: WalletDetailModel(id: id, ctx: ctx), accountID: acc)
                        case .item(let id): GenericItemDestination(ctx: ctx, id: id)
                        }
                    }
            }
        }
        .navigationSplitViewStyle(.balanced)
        .compactTabBarVisibility(model.router.path.isEmpty)
        .onChange(of: model.router.path) { _, p in
            ctx.navigation.walletsPath = p
            if p.isEmpty { Task { await reload() } }
        }
        .sheet(item: $router.sheet, onDismiss: { Task { await reload() } }) { sheet in
            Group {
                switch sheet {
                case .create: WalletCreateView(model: WalletCreateModel(ctx: ctx))
                case .importMnemonic: MnemonicImportView(model: MnemonicImportModel(ctx: ctx))
                case .importKey: SingleKeyImportView(model: SingleKeyImportModel(ctx: ctx, watchOnly: false))
                case .watch: SingleKeyImportView(model: SingleKeyImportModel(ctx: ctx, watchOnly: true))
                }
            }
            .ocrBufferOverlay(ctx: ctx)
            .sheetHUD(ctx.hud)
        }
        .task { await reload() }
        .onChange(of: ctx.itemsRevision) { _, _ in
            if ctx.navigation.selectedTab == .wallets { Task { await reload() } }
        }
        .onChange(of: ctx.navigation.selectedTab) { _, tab in
            if tab == .wallets, loadedRevision != ctx.itemsRevision { Task { await reload() } }
        }
    }

    @ViewBuilder private var detailRoot: some View {
        switch model.router.primaryRoute {
        case .detail(let id):
            WalletDetailView(model: WalletDetailModel(id: id, ctx: ctx)) {
                model.router.primaryRoute = nil
            }
            .id(id)
        case .account(let id, let acc):
            AccountDetailView(model: WalletDetailModel(id: id, ctx: ctx), accountID: acc)
                .id("\(id)-\(acc)")
        case .item(let id):
            GenericItemDestination(ctx: ctx, id: id) {
                model.router.primaryRoute = nil
            }
            .id(id)
        case nil:
            DetailPlaceholder(title: "钱包", systemImage: "wallet.bifold", description: "从左侧选择一项查看详情")
        }
    }

    private func reload() async {
        let rev = ctx.itemsRevision
        await model.load()
        await search.run()
        loadedRevision = rev
    }

    private var list: some View {
        @Bindable var router = model.router
        return List(selection: $router.primaryRoute) {
            if let targetID = model.firstUnbackedID {
                Section {
                    NavigationLink(value: WalletRoute.detail(targetID)) {
                        VStack(alignment: .leading, spacing: 4) {
                            Label("\(model.unbackedCount) 个钱包尚未备份助记词。请尽快抄写并完成抽查。", systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange).font(.subheadline)
                            Text("轻点前往备份或标记为已备份")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
            Section {
                ForEach(model.rows) { row in
                    NavigationLink(value: WalletRoute.detail(row.id)) { WalletRowView(row: row) }
                        .swipeActions(edge: .trailing) {
                            Button { Task { await model.archive(row.id) } } label: { Label("归档", systemImage: "archivebox") }.tint(.indigo)
                        }
                        .contextMenu {
                            Button { Task { await model.archive(row.id) } } label: { Label("归档", systemImage: "archivebox") }
                        }
                }
            }
        }
        .mpList()
        .safeAreaPadding(.bottom, 72)
        .emptyState(model.rows.isEmpty, "还没有钱包", systemImage: "wallet.bifold")
    }
}

struct WalletRowView: View {
    let row: ItemRow

    var body: some View {
        HStack(spacing: Metrics.rowSpacing) {
            Avatar(text: row.title)
            VStack(alignment: .leading, spacing: Metrics.textSpacing) {
                Text(row.title)
                Text("\(kindText) · \(row.subtitle)").font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            if case .wallet(let w) = row.item.payload, !w.backedUp {
                StatusBadge(text: "未备份", systemImage: "exclamationmark.triangle.fill", color: .orange)
            }
        }
    }

    private var kindText: String {
        guard case .wallet(let w) = row.item.payload else { return "" }
        switch w.kind { case .hd: return L("助记词"); case .privateKey: return L("私钥"); case .watch: return L("观察") }
    }
}

struct WalletCreateView: View {
    @State var model: WalletCreateModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                switch model.step {
                case .name: nameStep
                case .words: wordsStep
                case .quiz: quizStep
                case .done: ContentUnavailableView("完成", systemImage: "checkmark.circle.fill")
                }
            }
            .navigationTitle("创建钱包").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if model.step == .name { Button("取消") { dismiss() } }
                }
            }
            .interactiveDismissDisabled(model.step == .words || model.step == .quiz)
            .onChange(of: model.step) { _, s in if s == .done { dismiss() } }
        }
    }

    private var nameStep: some View {
        Form {
            Section("名称") { TextField("钱包名称", text: $model.name) }
            Section("助记词长度") {
                Picker("单词数", selection: $model.wordCount) { Text("12 个单词").tag(12); Text("24 个单词").tag(24) }
                    .pickerStyle(.segmented)
            }
            Section {
                SecureField("BIP39 密码短语（可选）", text: $model.passphrase)
            } footer: { Text("密码短语会参与派生。丢失密码短语将无法恢复资产。") }
            Section("链") {
                ForEach(Chain.allCases, id: \.self) { chain in
                    Toggle(chain.displayName, isOn: Binding(
                        get: { model.chains.contains(chain) },
                        set: { if $0 { model.chains.insert(chain) } else { model.chains.remove(chain) } }))
                }
            }
            Section { Button("下一步") { Task { await model.create() } }.disabled(!model.canCreate) }
        }
        .mpForm()
    }

    private var wordsStep: some View {
        Form {
            Section {
                Text("请按顺序抄写以下单词，并离线保存。任何人拿到它们就能转走你的资产。").font(.subheadline)
            }
            Section("助记词") { MnemonicGrid(words: model.words) }
            Section {
                Button("我已抄写，开始抽查") { model.startQuiz() }
                Button("跳过（钱包将标记为未备份）", role: .destructive) { model.skip() }
            }
        }
        .mpForm()
        .captureShield()
    }

    private var quizStep: some View {
        Form {
            Section { Text("请输入以下位置的单词").font(.subheadline) }
            ForEach(model.quizIndices, id: \.self) { i in
                Section("第 \(i + 1) 个单词") {
                    TextField("单词", text: Binding(get: { model.answers[i] ?? "" }, set: { model.answers[i] = $0 }))
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                }
            }
            Section {
                Button("验证") { Task { await model.verifyQuiz() } }
                Button("跳过（钱包将标记为未备份）", role: .destructive) { model.skip() }
            }
        }
        .mpForm()
    }
}

/// Blurred numbered word grid (tap to reveal).
struct MnemonicGrid: View {
    let words: [String]
    @State private var visible = false

    var body: some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
            ForEach(Array(words.enumerated()), id: \.offset) { i, w in
                HStack(spacing: 4) {
                    Text("\(i + 1)").font(.caption2).foregroundStyle(.secondary)
                    Text(w).font(.system(.callout, design: .monospaced))
                    Spacer(minLength: 0)
                }
            }
        }
        .blur(radius: visible ? 0 : 8)
        .overlay { if !visible { Label("轻点显示", systemImage: "eye") } }
        .contentShape(Rectangle())
        .onTapGesture { visible.toggle() }
        .padding(.vertical, Metrics.textSpacing * 3)
    }
}

struct MnemonicImportView: View {
    @State var model: MnemonicImportModel
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focus: Int?

    var body: some View {
        NavigationStack {
            Form {
                Section("名称") { TextField("钱包名称", text: $model.name) }
                Section {
                    Picker("单词数", selection: $model.wordCount) {
                        ForEach([12, 15, 18, 21, 24], id: \.self) { Text("\($0)").tag($0) }
                    }
                    PasteButton(payloadType: String.self) { s in
                        if let t = s.first { Task { @MainActor in model.paste(t) } }
                    }
                }
                Section {
                    ForEach(0..<model.wordCount, id: \.self) { i in wordRow(i) }
                } header: { Text("助记词") } footer: {
                    let st = model.status
                    Text(st.text).foregroundStyle(st.ok ? .green : .secondary)
                }
                Section { SecureField("BIP39 密码短语（可选）", text: $model.passphrase) }
            }
            .mpForm()
            .navigationTitle("导入助记词").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("导入") { Task { if await model.save() { dismiss() } } }.disabled(!model.status.ok)
                }
            }
            .onChange(of: model.focusedIndex) { _, i in focus = i }
            .captureShield()
        }
    }

    private func wordRow(_ i: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("\(i + 1)").font(.caption).foregroundStyle(.secondary).frame(width: 24, alignment: .trailing)
                TextField("", text: Binding(get: { model.words[i] }, set: { model.edit($0, at: i) }))
                    .focused($focus, equals: i)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .font(.system(.body, design: .monospaced))
                    .foregroundStyle(model.isInvalid(i) ? .red : .primary)
                    .onSubmit {
                        if let s = model.suggestions(for: i).first { model.pick(s, at: i) } else { focus = i + 1 }
                    }
            }
            if focus == i, !model.suggestions(for: i).isEmpty {
                HStack {
                    ForEach(model.suggestions(for: i), id: \.self) { s in
                        Button(s) { model.pick(s, at: i) }.buttonStyle(.bordered).font(.caption)
                    }
                }
            }
        }
    }
}

struct SingleKeyImportView: View {
    @State var model: SingleKeyImportModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("名称") { TextField("名称", text: $model.name) }
                if model.watchOnly {
                    Section("链") {
                        Picker("链", selection: $model.chain) {
                            ForEach(Chain.allCases, id: \.self) { Text($0.displayName).tag($0) }
                        }
                    }
                }
                Section {
                    TextField(model.watchOnly ? "地址" : "私钥（hex / WIF / Base58）", text: $model.text, axis: .vertical)
                        .font(.system(.body, design: .monospaced)).textInputAutocapitalization(.never).autocorrectionDisabled()
                } footer: {
                    if model.watchOnly, !model.text.isEmpty, !model.isValid {
                        Text("地址格式不正确").foregroundStyle(.red)
                    } else if !model.watchOnly {
                        Text("支持 ETH/EVM（hex）、BTC（WIF）、SOL（Base58 64 字节）、TRON")
                    }
                }
            }
            .mpForm()
            .navigationTitle(model.watchOnly ? "观察地址" : "导入私钥").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("存储") { Task { if await model.save() { dismiss() } } }.disabled(!model.isValid)
                }
            }
        }
    }
}
#endif
