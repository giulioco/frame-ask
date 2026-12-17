import SwiftUI

@main
struct FrameAskApp: App {
    @StateObject private var app = AppModel()

    var body: some Scene {
        WindowGroup {
            ContentView(frame: app.frame)
                .environmentObject(app)
        }
    }
}
