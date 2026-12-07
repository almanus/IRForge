import SwiftUI

/// A remote laid out like a physical one: known buttons in their usual places, everything else
/// in a grid underneath. In edit mode, tapping a key offers signal details, rename and delete.
struct RemoteView: View {
    let remote: SavedRemote
    var editing = false
    var onChange: ((SavedRemote) -> Void)?

    @State private var selected: SavedButton?
    @State private var inspecting: SavedButton?
    @State private var renaming: SavedButton?
    @State private var newLabel = ""

    private static let placed: Set<String> = {
        var roles: Set<String> = ["power", "power_on", "power_off", "input", "mute", "vol_up", "vol_down",
                                  "ch_up", "ch_down", "up", "down", "left", "right", "ok", "back", "home",
                                  "menu", "exit", "info", "guide", "red", "green", "yellow", "blue",
                                  "rewind", "play", "pause", "play_pause", "stop", "forward", "prev", "next",
                                  "record"]
        for d in 0...9 { roles.insert("digit_\(d)") }
        return roles
    }()

    static let symbols: [String: String] = [
        "input": "rectangle.on.rectangle", "mute": "speaker.slash.fill", "back": "arrow.uturn.backward",
        "home": "house.fill", "menu": "line.3.horizontal", "exit": "xmark", "info": "info",
        "guide": "list.bullet.rectangle", "play": "play.fill", "pause": "pause.fill",
        "play_pause": "playpause.fill", "stop": "stop.fill", "rewind": "backward.fill",
        "forward": "forward.fill", "prev": "backward.end.fill", "next": "forward.end.fill",
        "record": "record.circle", "sleep": "moon.zzz.fill", "settings": "gearshape.fill",
        "subtitle": "captions.bubble.fill",
    ]

    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                VolumeWarning()
                IRLed()
                topRow
                controlCluster
                row(["back", "home", "menu", "exit", "info", "guide"])
                numberPad
                row(["rewind", "play", "play_pause", "pause", "stop", "forward"])
                row(["prev", "record", "next"])
                colorRow
                others
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 12)
            .frame(maxWidth: 430)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
        .background(Theme.remoteBackground.ignoresSafeArea())
        .environment(\.colorScheme, .dark)
        .confirmationDialog(selected?.label ?? "", isPresented: Binding(get: { selected != nil },
                                                                       set: { if !$0 { selected = nil } }),
                            titleVisibility: .visible, presenting: selected) { b in
            Button("Show signal") { inspecting = b }
            if onChange != nil {
                Button("Rename") { newLabel = b.label; renaming = b }
                Button("Delete", role: .destructive) { delete(b) }
            }
        }
        .sheet(item: $inspecting) { b in
            NavigationStack { SignalDetailView(title: b.label, signal: b.signal, code: b.code) }
                .presentationDetents([.medium, .large])
        }
        .alert("Rename button", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newLabel)
            Button("Save") { rename() }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
    }

    // MARK: Sections

    private var topRow: some View {
        HStack(alignment: .center) {
            key("power", .power, symbol: "power")
            Spacer()
            HStack(spacing: 14) {
                key("power_on", .round, text: "ON", hideIfMissing: true)
                key("power_off", .round, text: "OFF", hideIfMissing: true)
                key("input", .round, hideIfMissing: true)
                key("mute", .round, hideIfMissing: true)
            }
        }
    }

    private var controlCluster: some View {
        HStack(alignment: .center) {
            rocker(up: "vol_up", down: "vol_down", title: "VOL")
            Spacer(minLength: 8)
            dpad
            Spacer(minLength: 8)
            rocker(up: "ch_up", down: "ch_down", title: "CH")
        }
    }

    private func rocker(up: String, down: String, title: String) -> some View {
        VStack(spacing: 2) {
            key(up, .rocker, symbol: "plus")
            Text(title).font(.caption2.weight(.heavy)).foregroundStyle(.white.opacity(0.45))
            key(down, .rocker, symbol: "minus")
        }
        .padding(.vertical, 8)
        .frame(width: 68)
        .background(Capsule().fill(Theme.keyFill).overlay(Capsule().stroke(Theme.keyStroke)))
    }

    private var dpad: some View {
        ZStack {
            Circle().fill(Theme.keyFill).overlay(Circle().stroke(Theme.keyStroke))
            VStack {
                key("up", .arrow, symbol: "chevron.up")
                Spacer()
                key("down", .arrow, symbol: "chevron.down")
            }
            .padding(6)
            HStack {
                key("left", .arrow, symbol: "chevron.left")
                Spacer()
                key("right", .arrow, symbol: "chevron.right")
            }
            .padding(6)
            key("ok", .ok, text: "OK")
        }
        .frame(width: 196, height: 196)
    }

    @ViewBuilder private var numberPad: some View {
        if (0...9).contains(where: { remote.button("digit_\($0)") != nil }) {
            Grid(horizontalSpacing: 22, verticalSpacing: 16) {
                ForEach(0..<3, id: \.self) { r in
                    GridRow {
                        ForEach(1..<4, id: \.self) { c in key("digit_\(r * 3 + c)", .round, text: "\(r * 3 + c)") }
                    }
                }
                GridRow {
                    Color.clear.frame(width: 1, height: 1)
                    key("digit_0", .round, text: "0")
                    Color.clear.frame(width: 1, height: 1)
                }
            }
        }
    }

    @ViewBuilder private var colorRow: some View {
        let roles = ["red", "green", "yellow", "blue"]
        if roles.contains(where: { remote.button($0) != nil }) {
            HStack(spacing: 14) {
                ForEach(roles, id: \.self) { role in
                    key(role, .swatch(Self.swatch(role)), text: "")
                }
            }
        }
    }

    private static func swatch(_ role: String) -> Color {
        switch role {
        case "red": return .red
        case "green": return .green
        case "yellow": return .yellow
        default: return .blue
        }
    }

    @ViewBuilder private var others: some View {
        let rest = remote.buttons.filter { !Self.placed.contains($0.role) || remote.button($0.role)?.id != $0.id }
        if !rest.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("MORE").font(.caption.weight(.heavy)).foregroundStyle(.white.opacity(0.45))
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 10)], spacing: 10) {
                    ForEach(rest) { b in
                        RemoteKey(button: b, kind: .pill, text: b.label, symbol: nil, editing: editing) {
                            selected = b
                        }
                    }
                }
            }
        }
    }

    private func row(_ roles: [String]) -> some View {
        HStack(spacing: 18) {
            ForEach(roles.filter { remote.button($0) != nil }, id: \.self) { key($0, .round) }
        }
    }

    @ViewBuilder
    private func key(_ role: String, _ kind: RemoteKey.Kind, symbol: String? = nil, text: String? = nil,
                     hideIfMissing: Bool = false) -> some View {
        let b = remote.button(role)
        if b != nil || !hideIfMissing {
            let title = text ?? ButtonRoles.title(for: role, fallback: b?.label ?? role)
            RemoteKey(button: b, kind: kind, text: title, symbol: symbol ?? (text == nil ? Self.symbols[role] : nil),
                      editing: editing) {
                if let b { selected = b }
            }
        }
    }

    // MARK: Editing

    private func delete(_ b: SavedButton) {
        guard let onChange else { return }
        var r = remote
        r.buttons.removeAll { $0.id == b.id }
        onChange(r)
    }

    private func rename() {
        guard let b = renaming, let onChange else { return }
        var r = remote
        if let i = r.buttons.firstIndex(where: { $0.id == b.id }) {
            r.buttons[i].label = newLabel
            r.buttons[i].role = ButtonRoles.role(for: newLabel)
        }
        onChange(r)
        renaming = nil
    }
}

/// The little red "LED" at the top of the remote; it flashes whenever a code goes out.
struct IRLed: View {
    @Environment(IRTransmitter.self) private var tx
    @State private var lit = false

    var body: some View {
        Circle()
            .fill(lit ? Theme.accent : Color.white.opacity(0.14))
            .frame(width: 9, height: 9)
            .shadow(color: Theme.accent.opacity(lit ? 0.95 : 0), radius: lit ? 10 : 0)
            .onChange(of: tx.pulse) {
                lit = true
                Task {
                    try? await Task.sleep(for: .milliseconds(90))
                    withAnimation(.easeOut(duration: 0.3)) { lit = false }
                }
            }
            .accessibilityHidden(true)
    }
}

struct RemoteKey: View {
    enum Kind: Equatable {
        case round, power, ok, arrow, rocker, pill
        case swatch(Color)
    }

    let button: SavedButton?
    let kind: Kind
    let text: String
    let symbol: String?
    var editing = false
    var onEditTap: () -> Void = {}

    @Environment(IRTransmitter.self) private var tx
    @State private var presses = 0

    var body: some View {
        Button {
            if editing { onEditTap() }
        } label: {
            label
        }
        .buttonStyle(KeyStyle(kind: kind, enabled: button != nil, editing: editing) { pressed in
            guard let button, !editing else { return }
            if pressed {
                presses += 1
                tx.pressBegan(button.signal)
            } else {
                tx.pressEnded()
            }
        })
        .disabled(button == nil)
        .sensoryFeedback(.impact(weight: .medium, intensity: 0.7), trigger: presses)
        .accessibilityLabel(text.isEmpty ? (button?.label ?? "Button") : text)
    }

    @ViewBuilder private var label: some View {
        if let symbol {
            Image(systemName: symbol)
                .font(.system(size: kind == .power ? 24 : 19, weight: .bold))
        } else {
            Text(text)
                .font(kind == .pill ? .subheadline.weight(.semibold) : .title3.weight(.semibold))
                .lineLimit(2)
                .minimumScaleFactor(0.55)
                .multilineTextAlignment(.center)
                .padding(.horizontal, kind == .pill ? 10 : 2)
        }
    }
}

private struct KeyStyle: ButtonStyle {
    let kind: RemoteKey.Kind
    let enabled: Bool
    let editing: Bool
    let onPressChange: (Bool) -> Void

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        sized(configuration.label)
            .foregroundStyle(kind == .power || kind == .ok ? Color.white : Color.white.opacity(0.92))
            .background { background(pressed) }
            .overlay {
                if editing && enabled {
                    shape.stroke(Theme.accent, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                }
            }
            .contentShape(shape)
            .scaleEffect(pressed ? 0.9 : 1)
            .shadow(color: glow.opacity(pressed ? 0.75 : 0), radius: pressed ? 14 : 0)
            .opacity(enabled ? 1 : 0.25)
            .animation(.snappy(duration: 0.12), value: pressed)
            .onChange(of: pressed) { _, p in onPressChange(p) }
    }

    private var glow: Color {
        switch kind {
        case .swatch(let c): return c
        case .power: return .red
        default: return Theme.accent
        }
    }

    private var shape: AnyShape {
        switch kind {
        case .pill, .swatch: return AnyShape(Capsule())
        default: return AnyShape(Circle())
        }
    }

    @ViewBuilder private func sized<V: View>(_ v: V) -> some View {
        switch kind {
        case .round: v.frame(width: 58, height: 58)
        case .power: v.frame(width: 64, height: 64)
        case .ok: v.frame(width: 78, height: 78)
        case .arrow: v.frame(width: 56, height: 52)
        case .rocker: v.frame(width: 60, height: 56)
        case .pill: v.frame(maxWidth: .infinity, minHeight: 46)
        case .swatch: v.frame(width: 62, height: 26)
        }
    }

    @ViewBuilder private func background(_ pressed: Bool) -> some View {
        switch kind {
        case .round:
            Circle().fill(pressed ? Color.white.opacity(0.22) : Theme.keyFill)
                .overlay(Circle().stroke(Theme.keyStroke))
        case .power:
            Circle().fill(LinearGradient(colors: [Color(red: 1, green: 0.33, blue: 0.33), Color(red: 0.8, green: 0.1, blue: 0.2)],
                                         startPoint: .top, endPoint: .bottom))
                .brightness(pressed ? 0.12 : 0)
        case .ok:
            Circle().fill(Theme.accentGradient).brightness(pressed ? 0.12 : 0)
        case .arrow, .rocker:
            Circle().fill(pressed ? Color.white.opacity(0.14) : Color.clear)
        case .pill:
            Capsule().fill(pressed ? Color.white.opacity(0.22) : Theme.keyFill)
                .overlay(Capsule().stroke(Theme.keyStroke))
        case .swatch(let c):
            Capsule().fill(c.gradient).brightness(pressed ? 0.15 : 0)
        }
    }
}

/// A saved remote with editing and sharing.
struct SavedRemoteScreen: View {
    let remoteID: UUID
    @Environment(RemoteStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var editing = false
    @State private var renaming = false
    @State private var confirmDelete = false
    @State private var name = ""

    var body: some View {
        if let remote = store.remote(remoteID) {
            RemoteView(remote: remote, editing: editing) { store.update($0) }
                .navigationTitle(remote.name)
                .navigationBarTitleDisplayMode(.inline)
                .toolbarBackground(.hidden, for: .navigationBar)
                .toolbarColorScheme(.dark, for: .navigationBar)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(editing ? "Done" : "Edit") { withAnimation { editing.toggle() } }
                            .bold(editing)
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            if let url = RemoteStore.exportFile(remote) {
                                ShareLink(item: url) { Label("Share as Flipper .ir", systemImage: "square.and.arrow.up") }
                            }
                            Button("Rename", systemImage: "pencil") { name = remote.name; renaming = true }
                            Button("Delete remote", systemImage: "trash", role: .destructive) { confirmDelete = true }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                    }
                }
                .alert("Rename remote", isPresented: $renaming) {
                    TextField("Name", text: $name)
                    Button("Save") {
                        var r = remote
                        r.name = name
                        store.update(r)
                    }
                    Button("Cancel", role: .cancel) {}
                }
                .confirmationDialog("Delete \(remote.name)?", isPresented: $confirmDelete, titleVisibility: .visible) {
                    Button("Delete", role: .destructive) {
                        store.delete(remote)
                        dismiss()
                    }
                }
        } else {
            ContentUnavailableView("Remote deleted", systemImage: "trash")
        }
    }
}
