import Foundation
import Observation
import MPApplication
import MPDomain

/// Global search shared by every list tab: searches all kinds, never archived or deleted items (PRD §3, F-47).
/// Queries run against the in-memory `SearchIndex` after a short debounce, so typing does not
/// trigger one scan per keystroke.
@MainActor @Observable
public final class GlobalSearchModel {
    public var query = "" { didSet { if query != oldValue { schedule() } } }
    public private(set) var results: [ItemRow] = []
    let ctx: VaultContext
    let debounce: Duration
    private var pending: Task<Void, Never>?

    public init(ctx: VaultContext, debounce: Duration = .milliseconds(200)) { self.ctx = ctx; self.debounce = debounce }

    public var isSearching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    /// Results grouped by kind, in a fixed order: 密码, 验证码, 钱包, 笔记.
    public var groups: [(label: String, rows: [ItemRow])] {
        let order: [ItemKind] = [.login, .totp, .wallet, .note]
        return order.compactMap { kind in
            let rows = results.filter { $0.kind == kind }
            return rows.isEmpty ? nil : (ItemRow.label(kind), rows)
        }
    }

    /// Runs the current query now (also used to refresh after returning from a detail page).
    public func run() async {
        guard isSearching else {
            if !results.isEmpty { results = [] }
            return
        }
        let q = query
        let found = (try? await ctx.env.search(q, in: ctx.session)) ?? []
        guard q == query else { return }   // a newer query already replaced this one
        results = found.map(ItemRow.init)
    }

    /// Debounce: further typing cancels only the *wait*. The query itself runs in a fresh,
    /// non-cancelled task, because a cancelled task makes the database read fail.
    private func schedule() {
        pending?.cancel()
        guard isSearching else {
            if !results.isEmpty { results = [] }
            return
        }
        let delay = debounce
        pending = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            Task { @MainActor [weak self] in await self?.run() }
        }
    }
}

#if os(iOS)
import SwiftUI

/// Results list for `GlobalSearchModel`. Tapping a row opens `destination(row)` in the tab's detail column / stack.
struct GlobalSearchResults<Route: Hashable>: View {
    let model: GlobalSearchModel
    @Binding var selection: Route?
    let destination: (ItemRow) -> Route

    var body: some View {
        let groups = model.groups
        List(selection: $selection) {
            ForEach(groups, id: \.label) { group in
                Section {
                    ForEach(group.rows) { row in
                        NavigationLink(value: destination(row)) { ItemRowView(row: row, showKind: true) }
                    }
                } header: {
                    Text(group.label)
                } footer: {
                    if group.label == groups.last?.label { Text("已归档的项目不会出现在搜索结果中") }
                }
            }
        }
        .mpList()
        .overlay { if model.results.isEmpty { ContentUnavailableView.search(text: model.query) } }
    }
}

extension View {
    /// Always-visible global search field; replaces `content` with grouped results while typing.
    func globalSearch(_ model: GlobalSearchModel) -> some View {
        @Bindable var model = model
        return searchable(text: $model.query, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索所有项目")
    }
}

/// Swaps a tab's list for global results while a query is active.
struct SearchableTabContent<Route: Hashable, Content: View>: View {
    let search: GlobalSearchModel
    @Binding var selection: Route?
    let destination: (ItemRow) -> Route
    @ViewBuilder let content: () -> Content

    var body: some View {
        if search.isSearching {
            GlobalSearchResults(model: search, selection: $selection, destination: destination)
        } else {
            content()
        }
    }
}
#endif
