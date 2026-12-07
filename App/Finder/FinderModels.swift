import Foundation
import Observation

/// Which button the automatic searches send. Volume Up is the default because it is visible
/// on screen and sending it twice does not undo itself, unlike the Power toggle.
enum TestButton: String, CaseIterable, Identifiable, Codable {
    case volUp, power, mute, chUp
    var id: String { rawValue }

    var title: String {
        switch self {
        case .volUp: return "Volume Up"
        case .power: return "Power"
        case .mute: return "Mute"
        case .chUp: return "Channel Up"
        }
    }

    var symbol: String {
        switch self {
        case .volUp: return "speaker.plus"
        case .power: return "power"
        case .mute: return "speaker.slash"
        case .chUp: return "chevron.up.square"
        }
    }

    var dbButtons: [String] {
        switch self {
        case .volUp: return ["vol_up"]
        case .power: return ["power"]
        case .mute: return ["mute"]
        case .chUp: return ["ch_up"]
        }
    }

    var hint: String {
        switch self {
        case .volUp: return "Watch for the volume bar on screen."
        case .power: return "If it turns on and straight back off, that still counts as a reaction."
        case .mute: return "Watch for the mute icon. If it mutes and unmutes again, that still counts."
        case .chUp: return "Watch for the channel number changing."
        }
    }
}

/// Settings shared by the automatic searches.
struct FinderScope: Hashable {
    var category: DeviceCategory = .tv
    var brandID: Int?
    var brandName: String?
    var button: TestButton = .volUp

    /// Every code for the test button in this category, most likely first. The chosen brand's codes
    /// weigh far more, so they come first without excluding other brands (rebadged TVs are common).
    func items(in db: CodeDatabase) -> [TryItem] {
        db.candidates(buttons: button.dbButtons, categories: [category])
            .map { TryItem(candidate: $0, weight: weight($0)) }
            .sorted { $0.weight > $1.weight }
    }

    func weight(_ c: Candidate) -> Double {
        var w = Double(max(1, c.popularity))
        if let brandName, c.brands.contains(where: { $0.caseInsensitiveCompare(brandName) == .orderedSame }) {
            w *= 25
        }
        return w
    }
}

/// What the user is told a search was about, for headings and saved hits.
struct SearchContext: Hashable {
    var category: DeviceCategory
    var button: TestButton
    var title: String
}

@MainActor
@Observable
final class HalvingModel {
    enum Phase: Equatable {
        case ready, sending, asking, confirming, found, notFound
    }

    let items: [Int: TryItem]
    let context: SearchContext
    private(set) var search: HalvingSearch
    private(set) var phase: Phase = .ready
    private(set) var sentCount = 0
    private(set) var batchCount = 0

    private let db: CodeDatabase?
    private let tx: IRTransmitter

    init(items: [TryItem], context: SearchContext, db: CodeDatabase?, tx: IRTransmitter) {
        self.items = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        self.search = HalvingSearch(items: items.map { HalvingSearch.Item(id: $0.id, weight: $0.weight) })
        self.context = context
        self.db = db
        self.tx = tx
        if items.isEmpty { phase = .notFound }
    }

    var found: TryItem? { search.found.flatMap { items[$0.id] } }
    var remainingCount: Int { search.remaining.count }
    var totalCount: Int { items.count }

    /// Sends the next batch (or, once one code is left, that code on its own).
    func sendBatch() async {
        if search.isFinished {
            await sendFound()
            return
        }
        if search.batch.isEmpty { _ = search.nextBatch() }
        phase = .sending
        let ok = await play(search.batch.map(\.id))
        if phase == .sending { phase = ok ? .asking : .ready }
    }

    func answer(_ a: HalvingSearch.Answer) async {
        search.answer(a)
        if search.remaining.isEmpty {
            phase = .notFound
        } else if search.isFinished {
            await sendFound()
        } else {
            phase = .ready
            try? await Task.sleep(for: .milliseconds(700))
            if phase == .ready { await sendBatch() }
        }
    }

    func sendFound() async {
        guard let id = search.found?.id else { return }
        phase = .sending
        _ = await play([id])
        if phase == .sending { phase = .confirming }
    }

    func confirm(_ works: Bool) {
        phase = works ? .found : .notFound
    }

    func undo() {
        tx.cancelPlayback()
        search.undo()
        phase = search.batch.isEmpty ? .ready : .asking
    }

    func cancel() { tx.cancelPlayback() }

    private func play(_ ids: [Int]) async -> Bool {
        let batch = ids.compactMap { items[$0] }
        sentCount = 0
        batchCount = batch.count
        let db = self.db
        return await tx.playSequence(count: batch.count, signal: { batch[$0].signal(db) }) { [weak self] _ in
            self?.sentCount += 1
        }
    }
}

/// Plays codes one after another until the user taps "It reacted", then narrows the last couple of
/// seconds of codes down with a short halving search.
@MainActor
@Observable
final class BruteForceModel {
    enum Phase: Equatable { case ready, running, narrowing, exhausted }

    let items: [TryItem]
    let context: SearchContext
    private(set) var phase: Phase = .ready
    private(set) var position = 0          // index of the code being played
    private(set) var narrowing: HalvingModel?

    private var finishTimes: [Int: Date] = [:]
    private var startedAt: Date?
    private var startedIndex = 0
    private let db: CodeDatabase?
    private let tx: IRTransmitter
    private let reactionWindow: TimeInterval = 2.5

    init(items: [TryItem], context: SearchContext, db: CodeDatabase?, tx: IRTransmitter) {
        self.items = items
        self.context = context
        self.db = db
        self.tx = tx
    }

    var current: TryItem? { items.indices.contains(position) ? items[position] : nil }
    var progress: Double { items.isEmpty ? 0 : Double(position + 1) / Double(items.count) }

    /// Remaining time at the current pace.
    var remainingSeconds: Double? {
        guard let startedAt, position > startedIndex else { return nil }
        let rate = Date().timeIntervalSince(startedAt) / Double(position - startedIndex)
        return rate * Double(items.count - position)
    }

    func start(from index: Int = 0) async {
        guard index < items.count else { return }
        position = index
        startedIndex = index
        startedAt = Date()
        narrowing = nil
        phase = .running
        let items = self.items
        let db = self.db
        let ok = await tx.playSequence(count: items.count - index, signal: { items[index + $0].signal(db) }) {
            [weak self] i in
            guard let self else { return }
            let idx = index + i
            self.finishTimes[idx] = Date()
            self.position = min(idx + 1, self.items.count - 1)
        }
        if ok && phase == .running {
            phase = .exhausted
        }
    }

    /// "It reacted!": stop and narrow down the codes sent in the last few seconds.
    func reacted() {
        guard phase == .running else { return }
        tx.cancelPlayback()
        let now = Date()
        var window = finishTimes.filter { now.timeIntervalSince($0.value) <= reactionWindow }.map(\.key)
        if position < items.count, !window.contains(position) { window.append(position) }
        window.sort()
        narrowing = HalvingModel(items: window.map { items[$0] }, context: context, db: db, tx: tx)
        phase = .narrowing
    }

    func resume() async {
        await start(from: min(position + 1, max(0, items.count - 1)))
    }

    func stop() {
        tx.cancelPlayback()
        if phase == .running { phase = .ready }
    }
}

/// A ready-to-use remote for a brand without any setup: each button tries that brand's codes for it
/// in turn (most common first). Once something works, Quick Find can turn it into a saved remote.
@MainActor
@Observable
final class UniversalRemoteModel {
    static let buttons: [(role: String, title: String, symbol: String)] = [
        ("power", "Power", "power"), ("mute", "Mute", "speaker.slash.fill"),
        ("vol_up", "Vol +", "plus"), ("vol_down", "Vol −", "minus"),
        ("ch_up", "Ch +", "chevron.up"), ("ch_down", "Ch −", "chevron.down"),
        ("input", "Input", "rectangle.on.rectangle"), ("home", "Home", "house.fill"),
        ("ok", "OK", "circle.circle"), ("back", "Back", "arrow.uturn.backward"),
        ("play_pause", "Play/Pause", "playpause.fill"), ("menu", "Menu", "line.3.horizontal"),
    ]

    let scope: FinderScope
    private(set) var active: String?
    private(set) var sent = 0
    private(set) var total = 0
    private(set) var codes: [String: [Int]] = [:]

    private let db: CodeDatabase
    private let tx: IRTransmitter

    init(scope: FinderScope, db: CodeDatabase, tx: IRTransmitter) {
        self.scope = scope
        self.db = db
        self.tx = tx
        guard let brandID = scope.brandID else { return }
        for b in Self.buttons {
            codes[b.role] = db.candidates(buttons: [b.role], categories: [scope.category], brandID: brandID).map(\.id)
        }
    }

    func count(_ role: String) -> Int { codes[role]?.count ?? 0 }

    func toggle(_ role: String) async {
        if active == role {
            stop()
            return
        }
        guard let ids = codes[role], !ids.isEmpty else { return }
        active = role
        sent = 0
        total = ids.count
        let db = self.db
        await tx.playSequence(count: ids.count, signal: { db.signal(ids[$0]) }) { [weak self] _ in
            self?.sent += 1
        }
        if active == role { active = nil }
    }

    func stop() {
        tx.cancelPlayback()
        active = nil
    }
}
