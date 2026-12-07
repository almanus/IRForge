import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        TabView(selection: $model.selectedTab) {
            RemotesListView()
                .tabItem { Label("Remotes", systemImage: "av.remote.fill") }
                .tag(AppModel.AppTab.remotes)
            FindView()
                .tabItem { Label("Find", systemImage: "sparkle.magnifyingglass") }
                .tag(AppModel.AppTab.find)
            SettingsView()
                .tabItem { Label("Settings", systemImage: "gearshape.fill") }
                .tag(AppModel.AppTab.settings)
        }
    }
}

/// Shown when the volume is below maximum, because the dongle needs full output to drive its LED.
struct VolumeWarning: View {
    @Environment(IRTransmitter.self) private var tx

    var body: some View {
        if tx.dongleConnected && tx.volume < 0.99 {
            VStack(alignment: .leading, spacing: 8) {
                Label("Turn the volume all the way up. The dongle needs full output.",
                      systemImage: "speaker.wave.3.fill")
                    .font(.footnote.weight(.semibold))
                SystemVolumeSlider().frame(height: 30)
            }
            .padding(14)
            .background(Color.yellow.opacity(0.16), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }
}

/// Shared destinations so Find tools can be opened from any tab's navigation stack.
enum FindRoute: Hashable {
    case lookup(String)
    case halving(FinderScope)
    case halvingWithin(remoteIDs: [Int], category: DeviceCategory, button: TestButton)
    case bruteForce(FinderScope)
    case universal(FinderScope)
    case hits
    case macro(UUID?)
    case calibrate
}

struct FindDestination: View {
    let route: FindRoute

    var body: some View {
        switch route {
        case .lookup(let q):
            ModelLookupView(query: q)
        case .halving(let s):
            HalvingScreen(source: .scope(s))
        case .halvingWithin(let ids, let category, let button):
            HalvingScreen(source: .remotes(ids, category, button))
        case .bruteForce(let s):
            BruteForceScreen(scope: s)
        case .universal(let s):
            UniversalRemoteScreen(scope: s)
        case .hits:
            HitsView()
        case .macro(let id):
            MacroEditorView(macroID: id)
        case .calibrate:
            CalibrationView()
        }
    }
}
