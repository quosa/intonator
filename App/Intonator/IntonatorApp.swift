import SwiftUI

@main
struct IntonatorApp: App {
    @StateObject private var session = PracticeSession()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(session)
        }
    }
}
