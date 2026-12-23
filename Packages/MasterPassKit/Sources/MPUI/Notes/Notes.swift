import Foundation
import Observation
import MPApplication
import MPDomain

@MainActor @Observable
public final class NoteListModel {
    public enum Route: Hashable { case editor(ItemID?), item(ItemID) }
    public private(set) var rows: [ItemRow] = []
    public let router = Router<Route, NoSheet>()
    let ctx: VaultContext

    public init(ctx: VaultContext) { self.ctx = ctx }

    public func load() async {
        do {
            let items = try await ctx.env.list(ItemQuery.live.kinds([.note]), in: ctx.session)
            rows = items.map(ItemRow.init).sorted {
                if $0.favorite != $1.favorite { return $0.favorite }
                return $0.item.updatedAt > $1.item.updatedAt
            }
        } catch { ctx.hud.error(error) }
    }

    public func togglePin(_ row: ItemRow) async {
        guard case .note(var n) = row.item.payload else { return }
        n.pinned.toggle()
        var item = row.item
        item.payload = .note(n)
        await ctx.perform { try await ctx.env.save(item, secret: nil, in: ctx.session) }
        await load()
    }

    public func archive(_ id: ItemID) async { await ctx.archive([id]) { [weak self] in await self?.load() } }
    public func delete(_ id: ItemID) async { await ctx.trash([id]) { [weak self] in await self?.load() } }
}

/// Sheet type for tabs that present no sheets.
public enum NoSheet: Identifiable {
    public var id: Int { switch self {} }
}

/// Note editor: first line is the title, autosaves after 1 s idle; empty notes are discarded (F-40).
@MainActor @Observable
public final class NoteEditorModel {
    public var text = "" { didSet { if loaded, text != oldValue { scheduleSave() } } }
    public private(set) var id: ItemID?
    public private(set) var pinned = false
    public private(set) var isArchived = false
    public private(set) var saveCount = 0
    let ctx: VaultContext
    private var createdAt: Date?
    private var loaded = false
    private var saveTask: Task<Void, Never>?
    /// Save currently writing; awaited before the next one so writes stay ordered.
    private var inFlight: Task<Void, Never>?
    private var lastSaved = ""
    let debounce: Duration

    public init(id: ItemID?, ctx: VaultContext, debounce: Duration = .seconds(1)) {
        self.id = id; self.ctx = ctx; self.debounce = debounce
    }

    public var title: String {
        text.split(separator: "\n", maxSplits: 1).first.map { String($0).trimmingCharacters(in: .whitespaces) } ?? ""
    }

    public var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    public func load() async {
        defer { loaded = true }
        guard let id, let item = await ctx.fetchItem(id), case .note(let n) = item.payload else { return }
        pinned = n.pinned; createdAt = item.createdAt; isArchived = item.lifecycle.isArchived
        if case .note(let s)? = try? await ctx.env.reveal(id, in: ctx.session) {
            let body = s.body
            text = body.hasPrefix(n.title) ? body : (n.title.isEmpty ? body : n.title + "\n" + body)
        }
        lastSaved = text
    }

    /// Debounce: only the *sleep* is cancelled by further typing, never a write in progress.
    private func scheduleSave() {
        saveTask?.cancel()
        let delay = debounce
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.saveNow()
        }
    }

    /// Writes the current text. The write runs in its own task so cancelling the caller
    /// (typing again, leaving the screen) cannot abort a SQLite transaction midway.
    public func saveNow() async {
        saveTask?.cancel()
        await inFlight?.value
        guard !isEmpty, text != lastSaved else { return }
        let snapshot = text
        let noteID = id ?? ItemID()
        let item = Item(id: noteID, createdAt: createdAt ?? ctx.env.clock.now, payload: .note(Note(title: title, pinned: pinned)))
        let ctx = self.ctx
        let write = Task { @MainActor [weak self] in
            let ok = await ctx.perform { try await ctx.env.save(item, secret: .note(NoteSecret(body: snapshot)), in: ctx.session) }
            guard ok, let self else { return }
            self.id = noteID; self.createdAt = item.createdAt; self.lastSaved = snapshot; self.saveCount += 1
        }
        inFlight = write
        await write.value
    }

    /// On leaving: save pending edits, or discard (permanently) a note that became empty.
    /// Afterwards the decrypted body is dropped from memory.
    public func close() async {
        defer { release() }
        if isEmpty {
            saveTask?.cancel()
            if let id {
                try? await ctx.env.delete([id], in: ctx.session)
                try? await ctx.env.deletePermanently([id], in: ctx.session)
            }
            return
        }
        await saveNow()
    }

    private func release() {
        loaded = false        // stop `didSet` from scheduling a save of the cleared text
        text = ""
        lastSaved = ""
    }

    public func togglePin() async {
        pinned.toggle()
        lastSaved = ""
        await saveNow()
    }
}

#if os(iOS)
import SwiftUI

struct NotesTab: View {
    let ctx: VaultContext
    @State private var model: NoteListModel
    @State private var search: GlobalSearchModel
    @State private var loadedRevision = -1
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var newNoteNonce = UUID()

    init(ctx: VaultContext) {
        self.ctx = ctx
        let listModel = NoteListModel(ctx: ctx)
        listModel.router.path = ctx.navigation.notesPath
        _model = State(initialValue: listModel)
        _search = State(initialValue: GlobalSearchModel(ctx: ctx))
    }

    var body: some View {
        @Bindable var router = model.router
        NavigationSplitView(columnVisibility: $columnVisibility) {
            SearchableTabContent(search: search, selection: $router.primaryRoute, destination: { row in
                row.kind == .note ? NoteListModel.Route.editor(row.id) : NoteListModel.Route.item(row.id)
            }) { list }
                .globalSearch(search)
                .tabRoot("笔记", tabBarVisible: model.router.path.isEmpty) { ctx.ocrBuffer.isPresentingCapture = true }
                .floatingButton("新建笔记") {
                    newNoteNonce = UUID()
                    model.router.primaryRoute = .editor(nil)
                }
        } detail: {
            NavigationStack(path: $router.detailPath) {
                detailRoot
                    .navigationDestination(for: NoteListModel.Route.self) { route in
                        switch route {
                        case .editor(let id): NoteEditorView(model: NoteEditorModel(id: id, ctx: ctx))
                        case .item(let id): GenericItemDestination(ctx: ctx, id: id)
                        }
                    }
            }
        }
        .navigationSplitViewStyle(.balanced)
        .compactTabBarVisibility(model.router.path.isEmpty)
        .onChange(of: model.router.path) { _, path in
            ctx.navigation.setNotesPath(path)
            if path.isEmpty { Task { await reload() } }
        }
        .task { await reload() }
        .onChange(of: ctx.itemsRevision) { _, _ in
            if ctx.navigation.selectedTab == .notes { Task { await reload() } }
        }
        .onChange(of: ctx.navigation.selectedTab) { _, tab in
            if tab == .notes, loadedRevision != ctx.itemsRevision { Task { await reload() } }
        }
    }

    @ViewBuilder private var detailRoot: some View {
        switch model.router.primaryRoute {
        case .editor(let id):
            NoteEditorView(model: NoteEditorModel(id: id, ctx: ctx))
                .id(id.map { "note-\($0)" } ?? "new-\(newNoteNonce.uuidString)")
        case .item(let id):
            GenericItemDestination(ctx: ctx, id: id) {
                model.router.primaryRoute = nil
            }
            .id(id)
        case nil:
            DetailPlaceholder(title: "笔记", systemImage: "note.text", description: "从左侧选择一项查看详情")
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
            let pinned = model.rows.filter(\.favorite)
            let others = model.rows.filter { !$0.favorite }
            if pinned.isEmpty {
                Section { ForEach(others) { noteRow($0) } }
            } else {
                Section("置顶") { ForEach(pinned) { noteRow($0) } }
                if !others.isEmpty { Section("笔记") { ForEach(others) { noteRow($0) } } }
            }
        }
        .mpList()
        .safeAreaPadding(.bottom, 72)
        .emptyState(model.rows.isEmpty, "还没有笔记", systemImage: "note.text")
        .refreshable { await model.load() }
    }

    private func noteRow(_ row: ItemRow) -> some View {
        NavigationLink(value: NoteListModel.Route.editor(row.id)) {
            VStack(alignment: .leading, spacing: Metrics.textSpacing) {
                HStack(spacing: Metrics.textSpacing * 2) {
                    if row.favorite { Image(systemName: "pin.fill").foregroundStyle(.orange).font(.caption) }
                    Text(row.title).font(.body).lineLimit(1)
                }
                Text(row.item.updatedAt.formatted(date: .abbreviated, time: .shortened)).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) { Task { await model.delete(row.id) } } label: { Label("删除", systemImage: "trash") }
            Button { Task { await model.archive(row.id) } } label: { Label("归档", systemImage: "archivebox") }.tint(.indigo)
        }
        .swipeActions(edge: .leading) {
            Button { Task { await model.togglePin(row) } } label: { Label(row.favorite ? "取消置顶" : "置顶", systemImage: "pin") }.tint(.orange)
        }
        .contextMenu {
            Button { Task { await model.togglePin(row) } } label: { Label(row.favorite ? "取消置顶" : "置顶", systemImage: "pin") }
            Button { Task { await model.archive(row.id) } } label: { Label("归档", systemImage: "archivebox") }
            Button(role: .destructive) { Task { await model.delete(row.id) } } label: { Label("删除", systemImage: "trash") }
        }
    }
}

struct NoteEditorView: View {
    @State var model: NoteEditorModel
    @FocusState private var focused: Bool

    var body: some View {
        TextEditor(text: $model.text)
            .focused($focused)
            .scrollDismissesKeyboard(.interactively)
            .padding(.horizontal)
            .subpage(verbatim: model.title.isEmpty ? L("新笔记") : model.title)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { Task { await model.togglePin() } } label: { Image(systemName: model.pinned ? "pin.slash" : "pin") }
                        .disabled(model.isEmpty)
                }
            }
            .task {
                await model.load()
                if model.id == nil { focused = true }
            }
            .onDisappear { Task { await model.close() } }
    }
}
#endif
