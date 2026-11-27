import SwiftUI
import MPUI

@main
struct MasterPassApp: App {
    @State private var environment: AppEnvironment?

    var body: some Scene {
        WindowGroup {
            Group {
                if let environment {
                    RootView(environment: environment)
                } else {
                    ProgressView()
                }
            }
            .task {
                if environment == nil { environment = await CompositionRoot.make() }
            }
        }
    }
}
