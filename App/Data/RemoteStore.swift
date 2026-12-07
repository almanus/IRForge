import Foundation
import Observation

struct SavedButton: Codable, Identifiable, Hashable {
    var id = UUID()
    var label: String
    /// Canonical role ("power", "vol_up", "digit_1", ...) used for the remote layout, or "other".
    var role: String
    var signal: IRSignal
    /// Protocol parameters when known (shown in the signal viewer).
    var code: IRCodeRef? = nil
}

struct SavedRemote: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var category: DeviceCategory
    var buttons: [SavedButton]
    var createdAt = Date()

    func button(_ role: String) -> SavedButton? { buttons.first { $0.role == role } }

}

/// A code that a search found, kept so it can be reused or added to a remote later.
struct Hit: Codable, Identifiable, Hashable {
    var id = UUID()
    var date = Date()
    var title: String
    var detail: String
    var category: DeviceCategory
    var button: TestButton
    var signal: IRSignal
    var code: IRCodeRef?
    var candidateID: Int?
}

/// A sequence of button presses with delays, optionally repeated (e.g. "Movie night", a camera
/// intervalometer, or a sleep timer).
struct Macro: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var steps: [MacroStep] = []
    var repeatCount = 1
    var repeatEverySeconds = 0.0
    var symbol = "sparkles"
    var startDelaySeconds = 0.0
}

struct MacroStep: Codable, Identifiable, Hashable {
    var id = UUID()
    var remoteName: String
    var label: String
    var signal: IRSignal
    var presses = 1
    var delayAfterMs = 500
}

/// The user's remotes, stored as JSON in Application Support.
@MainActor
@Observable
final class RemoteStore {
    private(set) var remotes: [SavedRemote] = []
    private(set) var hits: [Hit] = []
    private(set) var macros: [Macro] = []

    private static let directory: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    init() {
        remotes = Self.load("remotes.json") ?? []
        hits = Self.load("hits.json") ?? []
        macros = Self.load("macros.json") ?? []
    }

    private static func load<T: Decodable>(_ name: String) -> T? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(name)) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    private static func write<T: Encodable>(_ value: T, _ name: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        try? data.write(to: directory.appendingPathComponent(name), options: .atomic)
    }

    func remote(_ id: UUID) -> SavedRemote? { remotes.first { $0.id == id } }

    func delete(_ remote: SavedRemote) {
        remotes.removeAll { $0.id == remote.id }
        save()
    }

    // MARK: Hits

    func addHit(_ hit: Hit) {
        hits.removeAll { $0.signal == hit.signal }
        hits.insert(hit, at: 0)
        if hits.count > 30 { hits.removeLast(hits.count - 30) }
        Self.write(hits, "hits.json")
    }

    func clearHits() {
        hits = []
        Self.write(hits, "hits.json")
    }

    /// Adds a found code to a remote (creating "Found codes" if needed).
    func addToRemote(_ hit: Hit, label: String, remoteID: UUID?) {
        let button = SavedButton(label: label, role: ButtonRoles.role(for: label), signal: hit.signal, code: hit.code)
        if let remoteID, var r = remote(remoteID) {
            r.buttons.append(button)
            update(r)
        } else {
            add(SavedRemote(name: "Found codes", category: hit.category, buttons: [button]))
        }
    }

    // MARK: Macros

    func saveMacro(_ macro: Macro) {
        if let i = macros.firstIndex(where: { $0.id == macro.id }) {
            macros[i] = macro
        } else {
            macros.append(macro)
        }
        Self.write(macros, "macros.json")
    }

    func deleteMacro(_ macro: Macro) {
        macros.removeAll { $0.id == macro.id }
        Self.write(macros, "macros.json")
    }

    func add(_ remote: SavedRemote) {
        remotes.append(remote)
        save()
    }

    func update(_ remote: SavedRemote) {
        guard let i = remotes.firstIndex(where: { $0.id == remote.id }) else { return }
        remotes[i] = remote
        save()
    }

    func delete(at offsets: IndexSet) {
        remotes.remove(atOffsets: offsets)
        save()
    }

    func move(from: IndexSet, to: Int) {
        remotes.move(fromOffsets: from, toOffset: to)
        save()
    }

    private func save() {
        Self.write(remotes, "remotes.json")
    }

    // MARK: Import / export

    func importFlipper(_ text: String, name: String) -> SavedRemote? {
        let entries = FlipperFile.parse(text)
        guard !entries.isEmpty else { return nil }
        let buttons = entries.map {
            SavedButton(label: $0.name, role: ButtonRoles.role(for: $0.name), signal: $0.signal)
        }
        let remote = SavedRemote(name: name, category: .other, buttons: buttons)
        add(remote)
        return remote
    }

    static func exportFile(_ remote: SavedRemote) -> URL? {
        let text = FlipperFile.export(remote.buttons.map { FlipperFile.Entry(name: $0.label, signal: $0.signal) },
                                      comment: remote.name + " (exported from IRForge)")
        let safe = remote.name.components(separatedBy: CharacterSet.alphanumerics.inverted).joined(separator: "_")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent((safe.isEmpty ? "remote" : safe) + ".ir")
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            return nil
        }
    }
}

/// Maps free-form button labels to the roles the remote layout knows. Mirrors build_db.py.
enum ButtonRoles {
    static let titles: [String: String] = [
        "power": "Power", "power_on": "On", "power_off": "Off", "vol_up": "Vol +", "vol_down": "Vol −",
        "mute": "Mute", "ch_up": "Ch +", "ch_down": "Ch −", "input": "Input", "menu": "Menu",
        "home": "Home", "back": "Back", "exit": "Exit", "ok": "OK", "up": "Up", "down": "Down",
        "left": "Left", "right": "Right", "info": "Info", "guide": "Guide", "play": "Play",
        "pause": "Pause", "play_pause": "Play/Pause", "stop": "Stop", "rewind": "Rewind",
        "forward": "Forward", "next": "Next", "prev": "Previous", "record": "Record",
        "netflix": "Netflix", "youtube": "YouTube", "sleep": "Sleep", "red": "Red", "green": "Green",
        "yellow": "Yellow", "blue": "Blue", "subtitle": "Subtitles", "settings": "Settings",
    ]

    private static let synonyms: [String: [String]] = [
        "power": ["power", "pwr", "power toggle", "on off", "onoff", "standby", "stby", "tv power"],
        "power_on": ["power on", "poweron", "on", "pwr on"],
        "power_off": ["power off", "poweroff", "off", "pwr off"],
        "vol_up": ["vol up", "volup", "vol+", "volume up", "volume+", "v+", "vol plus"],
        "vol_down": ["vol dn", "vol down", "voldown", "voldn", "vol-", "volume down", "volume-", "v-"],
        "mute": ["mute", "muting"],
        "ch_up": ["ch next", "ch up", "chup", "ch+", "channel up", "channel+", "p+", "prog+"],
        "ch_down": ["ch prev", "ch down", "chdown", "ch dn", "ch-", "channel down", "channel-", "p-", "prog-"],
        "input": ["input", "source", "src", "tv/av", "av"],
        "menu": ["menu", "setup"],
        "home": ["home", "smart hub", "smarthub"],
        "back": ["back", "return", "ret"],
        "exit": ["exit"],
        "ok": ["ok", "enter", "select"],
        "up": ["up"], "down": ["down"], "left": ["left"], "right": ["right"],
        "info": ["info", "display"], "guide": ["guide", "epg"],
        "play": ["play"], "pause": ["pause"], "play_pause": ["play pause", "play/pause"],
        "stop": ["stop"], "rewind": ["rewind", "rew"], "forward": ["fast forward", "ff", "fwd", "forward"],
        "next": ["next"], "prev": ["prev", "previous"], "record": ["record", "rec"],
        "netflix": ["netflix"], "youtube": ["youtube"], "sleep": ["sleep"],
        "red": ["red"], "green": ["green"], "yellow": ["yellow"], "blue": ["blue"],
        "subtitle": ["subtitle", "subtitles", "cc"], "settings": ["settings", "tools", "options"],
    ]

    private static let lookup: [String: String] = {
        var out: [String: String] = [:]
        for (role, names) in synonyms {
            for n in names { out[n.replacingOccurrences(of: " ", with: "")] = role }
        }
        return out
    }()

    static func role(for label: String) -> String {
        var t = label.lowercased().replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ")
        for prefix in ["key ", "btn ", "button ", "tv "] where t.hasPrefix(prefix) { t.removeFirst(prefix.count) }
        let compact = t.replacingOccurrences(of: " ", with: "")
        if let role = lookup[compact] { return role }
        if compact.count == 1, let d = compact.first, d.isNumber { return "digit_\(d)" }
        if let m = compact.range(of: #"^(num|digit|number|n)([0-9])$"#, options: .regularExpression) {
            return "digit_" + String(compact[m].last!)
        }
        return "other"
    }

    static func title(for role: String, fallback: String) -> String {
        if role.hasPrefix("digit_") { return String(role.dropFirst(6)) }
        return titles[role] ?? fallback
    }
}
