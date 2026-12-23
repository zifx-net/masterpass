#if os(iOS)
import SwiftUI
import MPApplication
import MPDomain

struct LoginsTab: View {
    let ctx: VaultContext
    @State private var model: LoginListModel
    @State private var search: GlobalSearchModel
    @State private var archiveAsk: ItemRow?
    @State private var loadedRevision = -1
    @State private var columnVisibility: NavigationSplitViewVisibility = .all

    init(ctx: VaultContext) {
        self.ctx = ctx
        let listModel = LoginListModel(ctx: ctx)
        listModel.router.path = ctx.navigation.loginsPath
        _model = State(initialValue: listModel)
        _search = State(initialValue: GlobalSearchModel(ctx: ctx))
    }

    var body: some View {
        @Bindable var router = model.router
        NavigationSplitView(columnVisibility: $columnVisibility) {
            SearchableTabContent(search: search, selection: $router.primaryRoute, destination: { row in
                row.kind == .login ? LoginRoute.detail(row.id) : LoginRoute.item(row.id)
            }) { list }
                .tabRoot("密码", tabBarVisible: model.router.path.isEmpty) { ctx.ocrBuffer.isPresentingCapture = true }
                .globalSearch(search)
                .floatingButton("新建密码") { model.router.present(.edit(nil)) }
        } detail: {
            NavigationStack(path: $router.detailPath) {
                detailRoot
                    .navigationDestination(for: LoginRoute.self) { route in
                        switch route {
                        case .detail(let id):
                            LoginDetailView(ctx: ctx, id: id, router: model.router)
                        case .history(let id):
                            PasswordHistoryView(model: PasswordHistoryModel(id: id, ctx: ctx))
                        case .item(let id):
                            GenericItemDestination(ctx: ctx, id: id)
                        }
                    }
            }
        }
        .navigationSplitViewStyle(.balanced)
        .compactTabBarVisibility(model.router.path.isEmpty)
        .onChange(of: model.router.path) { _, path in
            ctx.navigation.loginsPath = path
            if path.isEmpty { Task { await reload() } }
        }
        .sheet(item: $router.sheet, onDismiss: { Task { await reload() } }) { sheet in
            Group {
                switch sheet {
                case .edit(let id):
                    LoginEditView(model: LoginEditModel(id: id, ctx: ctx)) { createdID in
                        model.router.primaryRoute = .detail(createdID)
                    }
                }
            }
            .ocrBufferOverlay(ctx: ctx)
            .sheetHUD(ctx.hud)
        }
        .confirmationDialog("此密码关联了验证码", isPresented: Binding(get: { archiveAsk != nil }, set: { if !$0 { archiveAsk = nil } }),
                            titleVisibility: .visible, presenting: archiveAsk) { row in
            Button("归档密码和验证码") { Task { await model.archive(row.id, cascade: .includeLinkedTOTP) } }
            Button("仅归档密码") { Task { await model.archive(row.id, cascade: .itemOnly) } }
        }
        .task { await reload() }
        .onChange(of: ctx.itemsRevision) { _, _ in
            if ctx.navigation.selectedTab == .logins { Task { await reload() } }
        }
        .onChange(of: ctx.navigation.selectedTab) { _, tab in
            if tab == .logins, loadedRevision != ctx.itemsRevision { Task { await reload() } }
        }
    }

    @ViewBuilder private var detailRoot: some View {
        switch model.router.primaryRoute {
        case .detail(let id):
            LoginDetailView(ctx: ctx, id: id, router: model.router) {
                model.router.primaryRoute = nil
            }
            .id(id)
        case .history(let id):
            PasswordHistoryView(model: PasswordHistoryModel(id: id, ctx: ctx))
                .id(id)
        case .item(let id):
            GenericItemDestination(ctx: ctx, id: id) {
                model.router.primaryRoute = nil
            }
            .id(id)
        case nil:
            DetailPlaceholder(title: "密码", systemImage: "key", description: "从左侧选择一项查看详情")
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
            if !model.rows.isEmpty {
                if model.favorites.isEmpty {
                    Section("全部 · \(model.others.count)") { ForEach(model.others) { rowView($0) } }
                } else {
                    Section("收藏") { ForEach(model.favorites) { rowView($0) } }
                    Section("全部 · \(model.others.count)") { ForEach(model.others) { rowView($0) } }
                }
            }
        }
        .mpList()
        .safeAreaPadding(.bottom, 72)
        .emptyState(model.rows.isEmpty, "还没有密码", systemImage: "key")
        .refreshable { await model.load() }
    }

    private func rowView(_ row: ItemRow) -> some View {
        NavigationLink(value: LoginRoute.detail(row.id)) { ItemRowView(row: row) }
            .swipeActions(edge: .trailing) {
                Button(role: .destructive) { Task { await model.delete(row.id) } } label: { Label("删除", systemImage: "trash") }
                Button { requestArchive(row) } label: { Label("归档", systemImage: "archivebox") }.tint(.indigo)
                Button { Task { await model.copyPassword(row.id) } } label: { Label("拷贝密码", systemImage: "doc.on.doc") }.tint(.blue)
            }
            .swipeActions(edge: .leading) {
                Button { Task { await model.toggleFavorite(row) } } label: {
                    Label(row.favorite ? "取消收藏" : "收藏", systemImage: row.favorite ? "star.slash" : "star")
                }.tint(.yellow)
            }
            .contextMenu {
                Button { model.copyUsername(row) } label: { Label("拷贝用户名", systemImage: "person") }
                Button { Task { await model.copyPassword(row.id) } } label: { Label("拷贝密码", systemImage: "key") }
                Button { Task { await model.toggleFavorite(row) } } label: { Label(row.favorite ? "取消收藏" : "收藏", systemImage: "star") }
                Button { model.router.present(.edit(row.id)) } label: { Label("编辑", systemImage: "pencil") }
                Button { requestArchive(row) } label: { Label("归档", systemImage: "archivebox") }
                Button(role: .destructive) { Task { await model.delete(row.id) } } label: { Label("删除", systemImage: "trash") }
            }
    }

    private func requestArchive(_ row: ItemRow) {
        if row.hasLinkedTOTP { archiveAsk = row } else { Task { await model.archive(row.id, cascade: .itemOnly) } }
    }
}

/// Detail for non-login search results.
struct GenericItemDestination: View {
    let ctx: VaultContext
    let id: ItemID
    var onDeleted: (() -> Void)? = nil
    @State private var item: Item?

    var body: some View {
        Group {
            switch item?.kind {
            case .totp: OTPDetailView(ctx: ctx, id: id, onDeleted: onDeleted)
            case .wallet: WalletDetailView(model: WalletDetailModel(id: id, ctx: ctx), onDeleted: onDeleted)
            case .note: NoteEditorView(model: NoteEditorModel(id: id, ctx: ctx))
            case .login: LoginDetailView(ctx: ctx, id: id, router: nil, onDeleted: onDeleted)
            default: ProgressView()
            }
        }
        .task { item = await ctx.fetchItem(id) }
    }
}

struct LoginDetailView: View {
    let ctx: VaultContext
    let router: Router<LoginRoute, LoginSheet>?
    let onDeleted: (() -> Void)?
    @State private var model: LoginDetailModel
    @State private var editing = false
    @State private var askCascade: Bool?
    @State private var confirmDelete = false
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss

    init(ctx: VaultContext, id: ItemID, router: Router<LoginRoute, LoginSheet>?, onDeleted: (() -> Void)? = nil) {
        self.ctx = ctx; self.router = router; self.onDeleted = onDeleted
        _model = State(initialValue: LoginDetailModel(id: id, ctx: ctx))
    }

    var body: some View {
        List {
            header
            credentials
            if model.totp != nil { totpSection }
            if let urls = model.login?.urls, !urls.isEmpty { websites(urls) }
            if let fields = model.login?.fields, !fields.isEmpty { customFields(fields) }
            if model.hasNotes {
                Section("备注") {
                    HStack(alignment: .top) {
                        if let notes = model.revealedNotes {
                            Text(notes)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                                .onTapGesture { Task { await model.copyNotes() } }
                        } else {
                            Text("轻点显示")
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                                .onTapGesture { Task { await model.toggleNotesReveal() } }
                        }
                        Button { Task { await model.toggleNotesReveal() } } label: {
                            Image(systemName: model.notesRevealed ? "eye.slash" : "eye")
                        }
                        .buttonStyle(.borderless)
                    }
                    .contextMenu { Button("拷贝") { Task { await model.copyNotes() } } }
                }
            }
            if model.historyCount > 0 {
                Section {
                    NavigationLink("密码历史（\(model.historyCount)）", value: LoginRoute.history(model.id))
                }
            }
            bottomActions
        }
        .mpList()
        .safeAreaPadding(.bottom, 72)
        .subpage(verbatim: model.login?.title ?? "")
        .floatingButton("编辑", systemImage: "pencil") { editing = true }
        .sheet(isPresented: $editing, onDismiss: { Task { await model.load() } }) {
            LoginEditView(model: LoginEditModel(id: model.id, ctx: ctx))
                .ocrBufferOverlay(ctx: ctx)
                .sheetHUD(ctx.hud)
        }
        .confirmationDialog("此密码关联了验证码", isPresented: Binding(get: { askCascade != nil }, set: { if !$0 { askCascade = nil } }),
                            titleVisibility: .visible, presenting: askCascade) { archive in
            Button(archive ? "归档密码和验证码" : "取消归档密码和验证码") { Task { await model.setArchived(archive, cascade: .includeLinkedTOTP) } }
            Button(archive ? "仅归档密码" : "仅取消归档密码") { Task { await model.setArchived(archive, cascade: .itemOnly) } }
        }
        .confirmationDialog("删除后会移到“最近删除”，保留 30 天", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("删除密码", role: .destructive) {
                Task {
                    if await model.delete() {
                        if let onDeleted { onDeleted() } else { dismiss() }
                    }
                }
            }
        }
        .task { await model.load() }
        .onDisappear { model.releaseSecrets() }
    }

    @ViewBuilder private var header: some View {
        let title = model.login?.title ?? ""
        let firstURL = model.login?.urls.first
        DetailHeader(title: title, subtitle: firstURL ?? model.login?.username ?? "") {
            Avatar(text: title.isEmpty ? "?" : title, size: Metrics.heroAvatar)
        } badge: {
            if model.isArchived { StatusBadge(text: "已归档", systemImage: "archivebox.fill", color: .indigo) }
        }
        QuickActionBar(actions: quickActions(firstURL))
    }

    private func quickActions(_ firstURL: String?) -> [QuickAction] {
        var actions = [
            QuickAction(title: "拷贝用户名", systemImage: "person") { model.copyUsername() },
            QuickAction(title: "拷贝密码", systemImage: "key") { Task { await model.copyPassword() } },
        ]
        if model.totp != nil {
            actions.append(QuickAction(title: "拷贝验证码", systemImage: "timer") { model.copyCode() })
        }
        if let firstURL, let u = LoginDetailModel.openURL(firstURL) {
            actions.append(QuickAction(title: "打开网站", systemImage: "safari") { openURL(u) })
        }
        return actions
    }

    private var credentials: some View {
        Section {
            if let user = model.login?.username, !user.isEmpty {
                LabeledContent("用户名") { Text(user) }
                    .contentShape(Rectangle()).onTapGesture { model.copyUsername() }
                    .contextMenu { Button("拷贝用户名") { model.copyUsername() } }
            }
            HStack {
                LabeledContent("密码") {
                    Text(model.revealed ? (model.secret?.password ?? "") : "••••••••••")
                        .font(.system(.body, design: .monospaced))
                }
                .contentShape(Rectangle()).onTapGesture { Task { await model.copyPassword() } }
                Button { Task { await model.toggleReveal() } } label: {
                    Image(systemName: model.revealed ? "eye.slash" : "eye")
                }.buttonStyle(.borderless)
            }
            .contextMenu { Button("拷贝密码") { Task { await model.copyPassword() } } }
        }
    }

    private var totpSection: some View {
        Section("两步验证码 · \(model.linkedTOTPTitle ?? "")") {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                if let window = model.code(at: context.date) {
                    HStack {
                        Text(OTPFormatting.group(window.current)).font(.system(.title2, design: .monospaced).weight(.semibold))
                            .foregroundStyle(window.isUrgent ? .red : .primary)
                        Spacer()
                        CountdownRing(remaining: window.secondsRemaining, period: model.totp?.entry.period ?? 30)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { model.copyCode() }
                }
            }
        }
    }

    private func websites(_ urls: [String]) -> some View {
        Section("网站") {
            ForEach(urls, id: \.self) { url in
                Button {
                    if let u = LoginDetailModel.openURL(url) { openURL(u) }
                } label: {
                    HStack { Text(url).foregroundStyle(.tint); Spacer(); Image(systemName: "safari") }
                }
            }
        }
    }

    private func customFields(_ fields: [CustomField]) -> some View {
        Section("自定义字段") {
            ForEach(fields) { field in
                if field.isSecret {
                    let isRevealed = model.isFieldRevealed(field.id)
                    HStack {
                        LabeledContent(field.key) {
                            Text(model.fieldValue(field))
                                .font(.system(.body, design: .monospaced))
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { Task { await model.copy(field: field) } }
                        Button { Task { await model.toggleFieldReveal(field.id) } } label: {
                            Image(systemName: isRevealed ? "eye.slash" : "eye")
                        }
                        .buttonStyle(.borderless)
                    }
                    .contextMenu { Button("拷贝") { Task { await model.copy(field: field) } } }
                } else {
                    LabeledContent(field.key) {
                        Text(model.fieldValue(field))
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { Task { await model.copy(field: field) } }
                    .contextMenu { Button("拷贝") { Task { await model.copy(field: field) } } }
                }
            }
        }
    }

    private var bottomActions: some View {
        Section {
            Button(model.isArchived ? "取消归档" : "归档") {
                let archive = !model.isArchived
                if model.hasLinkedTOTP { askCascade = archive } else {
                    Task { await model.setArchived(archive, cascade: .itemOnly) }
                }
            }
            Button("删除", role: .destructive) { confirmDelete = true }
        }
    }
}

struct PasswordHistoryView: View {
    @State var model: PasswordHistoryModel

    var body: some View {
        List(Array(model.entries.enumerated()), id: \.offset) { _, entry in
            VStack(alignment: .leading, spacing: Metrics.textSpacing) {
                BlurredSecret(text: entry.password)
                Text("替换于 \(entry.replacedAt.formatted(date: .abbreviated, time: .shortened))")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            .contextMenu { Button("拷贝") { model.copy(entry) } }
        }
        .mpList()
        .emptyState(model.entries.isEmpty, "没有密码历史", systemImage: "clock.arrow.circlepath", hint: nil)
        .subpage("密码历史")
        .task { await model.load() }
        .onDisappear { model.release() }
    }
}
#endif
