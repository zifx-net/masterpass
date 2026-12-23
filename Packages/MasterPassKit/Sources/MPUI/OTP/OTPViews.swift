#if os(iOS)
import AVFoundation
import SwiftUI
import VisionKit
import MPDomain
import MPOTP

struct CountdownRing: View {
    let remaining: Int
    let period: Int

    var body: some View {
        ZStack {
            Circle().stroke(Color.secondary.opacity(0.2), lineWidth: 3)
            Circle()
                .trim(from: 0, to: CGFloat(remaining) / CGFloat(max(period, 1)))
                .stroke(remaining <= 5 ? Color.red : Color.accentColor, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.linear(duration: 1), value: remaining)
            Text("\(remaining)").font(.caption2.monospacedDigit()).foregroundStyle(remaining <= 5 ? .red : .secondary)
        }
        .frame(width: 28, height: 28)
    }
}

struct OTPTab: View {
    let ctx: VaultContext
    @State private var model: OTPListModel
    @State private var search: GlobalSearchModel
    @State private var deleteAsk: ItemID?
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    init(ctx: VaultContext) {
        self.ctx = ctx
        let listModel = OTPListModel(ctx: ctx)
        listModel.router.path = ctx.navigation.otpPath
        _model = State(initialValue: listModel)
        _search = State(initialValue: GlobalSearchModel(ctx: ctx))
    }

    var body: some View {
        @Bindable var router = model.router
        NavigationSplitView(columnVisibility: $columnVisibility) {
            SearchableTabContent(search: search, selection: $router.primaryRoute, destination: { row in
                row.kind == .totp ? OTPListModel.Route.detail(row.id) : OTPListModel.Route.item(row.id)
            }) { list }
                .globalSearch(search)
                .tabRoot("验证码", tabBarVisible: model.router.path.isEmpty) { ctx.ocrBuffer.isPresentingCapture = true }
                .floatingButton("添加验证码") { model.router.present(.add) }
        } detail: {
            NavigationStack(path: $router.detailPath) {
                detailRoot
                    .navigationDestination(for: OTPListModel.Route.self) { route in
                        switch route {
                        case .detail(let id): OTPDetailView(ctx: ctx, id: id)
                        case .item(let id): GenericItemDestination(ctx: ctx, id: id)
                        }
                    }
            }
        }
        .navigationSplitViewStyle(.balanced)
        .compactTabBarVisibility(model.router.path.isEmpty)
        .onChange(of: model.router.path) { _, path in
            ctx.navigation.otpPath = path
            if path.isEmpty { Task { await reload() } }
        }
        .sheet(item: $router.sheet, onDismiss: { Task { await reload() } }) { sheet in
            Group {
                switch sheet {
                case .add:
                    OTPAddView(model: OTPAddModel(ctx: ctx)) { createdID in
                        model.router.primaryRoute = .detail(createdID)
                    }
                case .edit(let id):
                    OTPAddView(model: OTPAddModel(ctx: ctx, editing: id))
                }
            }
            .ocrBufferOverlay(ctx: ctx)
            .sheetHUD(ctx.hud)
        }
        .confirmationDialog("删除验证码前，请先在对应网站上关闭两步验证，否则可能无法登录。",
                            isPresented: Binding(get: { deleteAsk != nil }, set: { if !$0 { deleteAsk = nil } }),
                            titleVisibility: .visible, presenting: deleteAsk) { id in
            Button("删除验证码", role: .destructive) { Task { await model.delete(id) } }
        }
        .onAppear { Task { await reload() } }
        .onDisappear { if ctx.navigation.selectedTab != .otp { model.release() } }
        .onChange(of: ctx.navigation.selectedTab) { _, tab in
            if tab == .otp { Task { await reload() } } else { model.release() }
        }
        .onChange(of: ctx.itemsRevision) { _, _ in
            if ctx.navigation.selectedTab == .otp,
               horizontalSizeClass == .regular || model.router.path.isEmpty {
                Task { await reload() }
            }
        }
    }

    @ViewBuilder private var detailRoot: some View {
        switch model.router.primaryRoute {
        case .detail(let id):
            OTPDetailView(ctx: ctx, id: id) {
                model.router.primaryRoute = nil
            }
            .id(id)
        case .item(let id):
            GenericItemDestination(ctx: ctx, id: id) {
                model.router.primaryRoute = nil
            }
            .id(id)
        case nil:
            DetailPlaceholder(title: "验证码", systemImage: "clock.badge.checkmark", description: "从左侧选择一项查看详情")
        }
    }

    private func reload() async {
        await model.load()
        await search.run()
    }

    private var list: some View {
        @Bindable var router = model.router
        return TimelineView(.periodic(from: .now, by: 1)) { context in
            List(selection: $router.primaryRoute) {
                if !model.rows.isEmpty {
                    if model.favorites.isEmpty {
                        Section("全部 · \(model.others.count)") {
                            ForEach(model.others) { rowView($0, date: context.date).tag(OTPListModel.Route.detail($0.id)) }
                        }
                    } else {
                        Section("收藏") {
                            ForEach(model.favorites) { rowView($0, date: context.date).tag(OTPListModel.Route.detail($0.id)) }
                        }
                        Section("全部 · \(model.others.count)") {
                            ForEach(model.others) { rowView($0, date: context.date).tag(OTPListModel.Route.detail($0.id)) }
                        }
                    }
                }
            }
            .mpList()
            .safeAreaPadding(.bottom, 72)
        }
        .emptyState(model.rows.isEmpty, "还没有验证码", systemImage: "clock.badge.checkmark")
        .refreshable { await model.load() }
    }

    private func rowView(_ row: OTPRow, date: Date) -> some View {
        let w = row.window(at: date)
        return HStack(spacing: Metrics.rowSpacing) {
            Avatar(text: row.entry.issuer)
            VStack(alignment: .leading, spacing: Metrics.textSpacing) {
                HStack(spacing: 4) {
                    Text(row.entry.issuer.isEmpty ? L("未命名") : row.entry.issuer)
                        .font(.subheadline)
                        .lineLimit(1)
                    if row.entry.favorite {
                        Image(systemName: "star.fill").foregroundStyle(.yellow).font(.caption2)
                    }
                }
                Text(OTPFormatting.group(w.current))
                    .font(.system(.title2, design: .monospaced).weight(.semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .foregroundStyle(w.isUrgent ? .red : .primary)
                if !row.entry.account.isEmpty {
                    Text(row.entry.account).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 6)
            VStack(alignment: .trailing, spacing: Metrics.textSpacing * 2) {
                CountdownRing(remaining: w.secondsRemaining, period: row.entry.period)
                if w.isUrgent { Text("下一个 \(OTPFormatting.group(w.next))").font(.caption2.monospaced()).foregroundStyle(.secondary).lineLimit(1) }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            model.copy(row, at: Date())
            if horizontalSizeClass == .regular {
                model.router.primaryRoute = .detail(row.id)
            }
        }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) { deleteAsk = row.id } label: { Label("删除", systemImage: "trash") }
            Button { Task { await model.archive(row.id) } } label: { Label("归档", systemImage: "archivebox") }.tint(.indigo)
        }
        .swipeActions(edge: .leading) {
            Button { Task { await model.toggleFavorite(row) } } label: {
                Label(row.entry.favorite ? "取消收藏" : "收藏", systemImage: row.entry.favorite ? "star.slash" : "star")
            }.tint(.yellow)
            Button { model.router.present(.edit(row.id)) } label: { Label("编辑", systemImage: "pencil") }.tint(.blue)
        }
        .contextMenu {
            Button { model.copy(row, at: Date()) } label: { Label("拷贝验证码", systemImage: "doc.on.doc") }
            Button { Task { await model.toggleFavorite(row) } } label: {
                Label(row.entry.favorite ? "取消收藏" : "收藏", systemImage: row.entry.favorite ? "star.slash" : "star")
            }
            Button { model.router.present(.edit(row.id)) } label: { Label("编辑", systemImage: "pencil") }
            Button { model.router.primaryRoute = .detail(row.id) } label: { Label("详细信息", systemImage: "info.circle") }
            Button { Task { await model.archive(row.id) } } label: { Label("归档", systemImage: "archivebox") }
            Button(role: .destructive) { deleteAsk = row.id } label: { Label("删除", systemImage: "trash") }
        }
    }
}

/// Add or edit a standalone TOTP entry.
struct OTPAddView: View {
    @State var model: OTPAddModel
    var onCreated: ((ItemID) -> Void)?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                OTPEntryForm(model: model)
                if let message = model.errorMessage { Section { Text(message).foregroundStyle(.red) } }
            }
            .mpForm()
            .navigationTitle(model.isEditing ? "编辑验证码" : "添加验证码").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("存储") {
                        Task {
                            if await model.save() > 0 {
                                if !model.isEditing, model.savedIDs.count == 1, let id = model.savedIDs.first {
                                    onCreated?(id)
                                }
                                dismiss()
                            }
                        }
                    }
                    .disabled(!model.canSave)
                }
            }
            .task { await model.load() }
        }
    }
}

/// Form sections for entering a TOTP secret: scan, manual Base32 or `otpauth://` link.
/// Shared by the standalone sheet and the 2FA section of the login editor.
struct OTPEntryForm: View {
    @Bindable var model: OTPAddModel

    var body: some View {
        let previews = model.previewEntries
        Group {
            if DataScannerViewController.isSupported { ScanSection(model: model) }
            if !previews.isEmpty { previewSection(previews) }
            if !model.isEditing {
                Picker("方式", selection: $model.mode) {
                    Text("手动输入").tag(OTPAddModel.Mode.manual)
                    Text("粘贴链接").tag(OTPAddModel.Mode.uri)
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
            }
            if model.mode == .manual { manual } else { uriSection }
        }
    }

    private func previewSection(_ entries: [(entry: TOTPEntry, seed: Data)]) -> some View {
        Section {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                ForEach(Array(entries.enumerated()), id: \.offset) { _, item in
                    let w = TOTPGenerator.window(for: item.entry, seed: item.seed, at: context.date)
                    HStack(spacing: Metrics.rowSpacing) {
                        VStack(alignment: .leading, spacing: Metrics.textSpacing) {
                            if !item.entry.issuer.isEmpty || !item.entry.account.isEmpty {
                                Text(previewLabel(for: item.entry))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Text(OTPFormatting.group(w.current))
                                .font(.system(.title2, design: .monospaced).weight(.semibold))
                                .monospacedDigit()
                                .foregroundStyle(w.isUrgent ? .red : .primary)
                        }
                        Spacer()
                        CountdownRing(remaining: w.secondsRemaining, period: item.entry.period)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { model.copyPreview(item, at: context.date) }
                }
            }
        } header: {
            if entries.count > 1 {
                Text("实时验证码 · \(entries.count)")
            } else {
                Text("实时验证码")
            }
        } footer: {
            Text("轻点验证码即可拷贝，方便首次绑定验证。")
        }
    }

    private func previewLabel(for entry: TOTPEntry) -> String {
        switch (entry.issuer.isEmpty, entry.account.isEmpty) {
        case (false, false): "\(entry.issuer) · \(entry.account)"
        case (false, true): entry.issuer
        case (true, false): entry.account
        case (true, true): ""
        }
    }

    private var manual: some View {
        Group {
            Section {
                if model.showsLabels {
                    TextField("服务名称（如 GitHub）", text: $model.issuer)
                    TextField("账户（可选）", text: $model.account).textInputAutocapitalization(.never)
                    Toggle("收藏", isOn: $model.favorite)
                }
                TextField("密钥（Base32）", text: $model.secret)
                    .font(.system(.body, design: .monospaced)).textInputAutocapitalization(.characters).autocorrectionDisabled()
            }
            Section("高级参数") {
                Toggle("Steam 验证码", isOn: $model.steam)
                if !model.steam {
                    Picker("算法", selection: $model.algorithm) {
                        ForEach(OTPAlgorithm.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    Picker("位数", selection: $model.digits) { Text("6").tag(6); Text("8").tag(8) }
                }
                Picker("周期", selection: $model.period) { Text("30 秒").tag(30); Text("60 秒").tag(60) }
            }
        }
    }

    private var uriSection: some View {
        Section {
            TextField("otpauth:// 或 otpauth-migration://", text: $model.uri, axis: .vertical)
                .font(.system(.footnote, design: .monospaced)).textInputAutocapitalization(.never).autocorrectionDisabled()
            PasteButton(payloadType: String.self) { strings in
                if let s = strings.first { Task { @MainActor in model.accept(scanned: s) } }
            }
        } footer: {
            if model.showsLabels { Text("支持 Google 身份验证器的“转移账号”二维码批量导入。") }
        }
    }
}

/// "扫描二维码" row. It owns the scanner presentation: a modifier on the parent `Group` would be
/// copied onto every child section, and those duplicate covers dismiss each other at once.
struct ScanSection: View {
    @Bindable var model: OTPAddModel
    @State private var scanning = false
    @State private var cameraDenied = false

    var body: some View {
        Section {
            Button { Task { await requestCamera() } } label: { Label("扫描二维码", systemImage: "qrcode.viewfinder") }
        }
        .fullScreenCover(isPresented: $scanning) {
            QRScannerScreen { text in model.accept(scanned: text); scanning = false } onCancel: { scanning = false }
        }
        .alert("无法使用相机", isPresented: $cameraDenied) {
            Button("好") {}
        } message: { Text("请在“设置 › MasterPass”中允许访问相机，或改用手动输入。") }
    }

    private func requestCamera() async {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: scanning = true
        case .notDetermined:
            if await AVCaptureDevice.requestAccess(for: .video) { scanning = true } else { cameraDenied = true }
        default: cameraDenied = true
        }
    }
}

/// Full-screen scanner with a cancel button (a cover has no swipe-to-dismiss).
struct QRScannerScreen: View {
    let onFound: (String) -> Void
    let onCancel: () -> Void

    var body: some View {
        QRScannerView(onFound: onFound)
            .ignoresSafeArea()
            .overlay(alignment: .topLeading) {
                Button("取消", action: onCancel)
                    .buttonStyle(.borderedProminent).tint(.black.opacity(0.6))
                    .padding()
            }
            .overlay(alignment: .bottom) {
                Text("将二维码置于取景框内").font(.footnote).foregroundStyle(.white)
                    .padding(8).background(.black.opacity(0.5), in: Capsule())
                    .modifier(HingeSafeBottomInsetModifier(baseInset: 40))
            }
    }
}

/// VisionKit QR scanner; only shown when `DataScannerViewController.isSupported`.
struct QRScannerView: UIViewControllerRepresentable {
    let onFound: (String) -> Void

    func makeUIViewController(context: Context) -> ScannerContainer {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])],
                                                qualityLevel: .balanced, isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        return ScannerContainer(scanner: scanner)
    }

    func updateUIViewController(_ vc: ScannerContainer, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onFound: onFound) }

    /// Hosts the scanner as a child and starts the camera only once on screen;
    /// `startScanning()` before that is ignored. (`DataScannerViewController` is not `open`.)
    final class ScannerContainer: UIViewController {
        let scanner: DataScannerViewController

        init(scanner: DataScannerViewController) {
            self.scanner = scanner
            super.init(nibName: nil, bundle: nil)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        override func viewDidLoad() {
            super.viewDidLoad()
            addChild(scanner)
            scanner.view.frame = view.bounds
            scanner.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.addSubview(scanner.view)
            scanner.didMove(toParent: self)
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            try? scanner.startScanning()
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            scanner.stopScanning()
        }
    }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let onFound: (String) -> Void
        private var done = false
        init(onFound: @escaping (String) -> Void) { self.onFound = onFound }

        func dataScanner(_ scanner: DataScannerViewController, didAdd items: [RecognizedItem], allItems: [RecognizedItem]) {
            for case .barcode(let code) in items {
                guard !done, let s = code.payloadStringValue else { continue }
                done = true
                scanner.stopScanning()
                onFound(s)
            }
        }
    }
}

struct OTPDetailView: View {
    let ctx: VaultContext
    let onDeleted: (() -> Void)?
    @State private var model: OTPDetailModel
    @State private var confirmDelete = false
    @State private var editing = false
    @State private var exportURI: String?
    @Environment(\.dismiss) private var dismiss

    init(ctx: VaultContext, id: ItemID, onDeleted: (() -> Void)? = nil) {
        self.ctx = ctx
        self.onDeleted = onDeleted
        _model = State(initialValue: OTPDetailModel(id: id, ctx: ctx))
    }

    var body: some View {
        Form {
            if let row = model.row {
                DetailHeader(title: row.entry.issuer, subtitle: row.entry.account) {
                    Avatar(text: row.entry.issuer, size: Metrics.heroAvatar)
                } badge: {
                    if model.isArchived { StatusBadge(text: "已归档", systemImage: "archivebox.fill", color: .indigo) }
                }
                Section {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        let w = row.window(at: context.date)
                        HStack(spacing: Metrics.rowSpacing) {
                            Text(OTPFormatting.group(w.current)).font(.system(.largeTitle, design: .monospaced).weight(.semibold))
                                .monospacedDigit()
                                .foregroundStyle(w.isUrgent ? .red : .primary)
                            Spacer()
                            CountdownRing(remaining: w.secondsRemaining, period: row.entry.period)
                        }
                        .contentShape(Rectangle()).onTapGesture { model.copy(at: context.date) }
                    }
                }
                Section {
                    LabeledContent("服务名称", value: row.entry.issuer)
                    if !row.entry.account.isEmpty { LabeledContent("账户", value: row.entry.account) }
                    LabeledContent("算法", value: row.entry.style == .steam ? "Steam" : row.entry.algorithm.rawValue)
                    LabeledContent("位数", value: "\(row.entry.digits)")
                    LabeledContent("周期", value: L("\(row.entry.period) 秒"))
                    if let title = model.linkedLoginTitle { LabeledContent("所属密码", value: title) }
                }
                if let exportURI {
                    Section("迁移链接") { BlurredSecret(text: exportURI).captureShield() }
                }
                Section {
                    Button("导出") { Task { exportURI = await model.exportURI() } }
                }
                Section {
                    Button(model.isArchived ? "取消归档" : "归档") { Task { await model.setArchived(!model.isArchived) } }
                    Button("删除", role: .destructive) { confirmDelete = true }
                }
            }
        }
        .mpForm()
        .subpage(verbatim: model.row?.entry.issuer ?? L("验证码"))
        .toolbar {
            if let fav = model.row?.entry.favorite {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { Task { await model.toggleFavorite() } } label: {
                        Image(systemName: fav ? "star.fill" : "star")
                            .foregroundStyle(fav ? .yellow : .secondary)
                            .accessibilityLabel(fav ? "取消收藏" : "收藏")
                    }
                }
            }
        }
        .floatingButton("编辑", systemImage: "pencil") { editing = true }
        .sheet(isPresented: $editing, onDismiss: { Task { await model.load() } }) {
            OTPAddView(model: OTPAddModel(ctx: ctx, editing: model.id))
                .ocrBufferOverlay(ctx: ctx)
                .sheetHUD(ctx.hud)
        }
        .confirmationDialog("删除验证码前，请先在对应网站上关闭两步验证，否则可能无法登录。", isPresented: $confirmDelete,
                            titleVisibility: .visible) {
            Button("删除验证码", role: .destructive) {
                Task {
                    if await model.delete() {
                        if let onDeleted { onDeleted() } else { dismiss() }
                    }
                }
            }
        }
        .task { await model.load() }
    }
}
#endif
