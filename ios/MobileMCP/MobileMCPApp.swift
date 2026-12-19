import SwiftUI

@main
struct MobileMCPApp: App {
    @StateObject private var model = ServerViewModel()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(model)
        }
    }
}
