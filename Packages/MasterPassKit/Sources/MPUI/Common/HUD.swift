import Foundation
import Observation

/// Top-of-screen toast with optional undo (PRD §3 反馈).
@MainActor @Observable
public final class HUDCenter {
    public struct Message: Identifiable, Equatable {
        public let id = UUID()
        public let text: String
        public let isError: Bool
        public let hasUndo: Bool
        public static func == (a: Message, b: Message) -> Bool { a.id == b.id }
    }

    public private(set) var current: Message?
    /// Incremented on success / error to drive `sensoryFeedback`.
    public private(set) var successTick = 0
    public private(set) var errorTick = 0
    private var undo: (@MainActor () async -> Void)?
    private var dismissTask: Task<Void, Never>?

    public init() {}

    public func show(_ text: String, undo: (@MainActor () async -> Void)? = nil) {
        present(Message(text: text, isError: false, hasUndo: undo != nil), undo: undo)
        successTick += 1
    }

    public func error(_ error: any Error) { self.error(ErrorPresenter.message(for: error)) }

    public func error(_ text: String) {
        present(Message(text: text, isError: true, hasUndo: false), undo: nil)
        errorTick += 1
    }

    public func performUndo() async {
        let action = undo
        dismiss()
        await action?()
    }

    public func dismiss() {
        dismissTask?.cancel()
        current = nil
        undo = nil
    }

    private func present(_ message: Message, undo: (@MainActor () async -> Void)?) {
        dismissTask?.cancel()
        current = message
        self.undo = undo
        let id = message.id
        dismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(undo == nil ? 2.5 : 5))
            guard !Task.isCancelled, self?.current?.id == id else { return }
            self?.dismiss()
        }
    }
}

/// Navigation state for one tab (TECH §1.10).
@MainActor @Observable
public final class Router<Route: Hashable, Sheet: Identifiable> {
    public var path: [Route] = []
    public var sheet: Sheet?

    public init() {}

    public func push(_ route: Route) { path.append(route) }
    public func pop() { if !path.isEmpty { path.removeLast() } }
    public func popToRoot() { path.removeAll() }
    public func present(_ sheet: Sheet) { self.sheet = sheet }
    public func dismissSheet() { sheet = nil }

    /// Primary route shown in the detail column of a `NavigationSplitView` (`path.first`).
    /// Setting a different route resets any nested detail sub-routes (`detailPath`).
    public var primaryRoute: Route? {
        get { path.first }
        set {
            if let newValue {
                if path.first != newValue { path = [newValue] }
            } else if !path.isEmpty {
                path = []
            }
        }
    }

    /// Secondary routes pushed inside the detail column's `NavigationStack` (`path.dropFirst()`).
    public var detailPath: [Route] {
        get { path.count > 1 ? Array(path.dropFirst()) : [] }
        set {
            guard let first = path.first else { return }
            let combined = [first] + newValue
            if path != combined { path = combined }
        }
    }
}
