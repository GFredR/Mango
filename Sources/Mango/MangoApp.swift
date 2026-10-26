import SwiftUI

@main
struct MangoApp: App {
    var body: some Scene {
        WindowGroup("Mango") {
            MainWindowView()
                .frame(minWidth: 980, minHeight: 640)
        }
        Settings {
            SettingsView()
        }
    }
}
