// Home screen (Phase 1).
//
// The home is the paired-computer list (todo: iPhone 配對流程 3/3):
// every paired computer with its online state, tap to connect, swipe to
// unbind. "新增電腦" opens the pairing screen (todo: iPhone 配對流程 2/3).

import SwiftUI

struct ContentView: View {
    var body: some View {
        NavigationStack {
            HostsScreen()
        }
    }
}

#Preview {
    ContentView()
}
