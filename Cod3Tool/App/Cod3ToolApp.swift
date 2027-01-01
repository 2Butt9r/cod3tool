// Cod3Tool — SwiftUI app entry (SwiftUI App lifecycle).

import SwiftUI

@main
struct Cod3ToolApp: App {
    @AppStorage("appearance.theme") private var themeRaw: String = AppTheme.system.rawValue

    var body: some Scene {
        WindowGroup {
            ContentView()
                .preferredColorScheme(AppTheme(rawValue: themeRaw)?.colorScheme)
        }
    }
}
