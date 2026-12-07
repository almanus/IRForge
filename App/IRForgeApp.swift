import SwiftUI

@main
struct IRForgeApp: App {
    @State private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(model)
                .environment(model.transmitter)
                .environment(model.store)
                .environment(model.macros)
                .tint(Theme.accent)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { model.transmitter.configure() }
        }
    }
}

@MainActor
@Observable
final class AppModel {
    let transmitter: IRTransmitter
    let store: RemoteStore
    let macros: MacroRunner
    let database: CodeDatabase?
    let search: ModelSearch?
    var selectedTab: AppTab = .remotes

    enum AppTab: Hashable { case remotes, find, settings }

    init() {
        let tx = IRTransmitter()
        transmitter = tx
        store = RemoteStore()
        macros = MacroRunner(tx: tx)
        let db = CodeDatabase.bundled()
        database = db
        search = db.map { ModelSearch(remotes: $0.remotes) }
    }

    private func savedButton(signalID: Int, button: String, label: String) -> SavedButton? {
        guard let db = database, let signal = db.signal(signalID) else { return nil }
        let role = button == "other" ? ButtonRoles.role(for: label) : button
        return SavedButton(label: label, role: role, signal: signal, code: db.code(of: signalID))
    }

    /// Turns a database remote into an editable remote with its signals inlined.
    func draft(from remote: DBRemote) -> SavedRemote {
        let buttons = database?.buttons(remote: remote.id).compactMap {
            savedButton(signalID: $0.signalID, button: $0.button, label: $0.label)
        } ?? []
        return SavedRemote(name: "\(remote.brand) \(remote.displayModel)", category: remote.category, buttons: buttons)
    }

    /// A full remote assembled around one code that is known to work.
    func assembledRemote(around candidate: Candidate, category: DeviceCategory) -> SavedRemote {
        let buttons = database?.assembleRemote(around: candidate.id).compactMap {
            savedButton(signalID: $0.signalID, button: $0.button, label: $0.label)
        } ?? []
        let brand = candidate.brands.first ?? "My"
        return SavedRemote(name: "\(brand) \(category.title)", category: category, buttons: buttons)
    }
}

/// Runs macros: button presses with delays, optionally repeated.
@MainActor
@Observable
final class MacroRunner {
    private(set) var running: UUID?
    private(set) var stepIndex = 0
    private(set) var round = 0
    private(set) var nextRunAt: Date?

    private let tx: IRTransmitter
    private var task: Task<Void, Never>?

    init(tx: IRTransmitter) { self.tx = tx }

    func run(_ macro: Macro) {
        stop()
        running = macro.id
        task = Task { [weak self] in
            guard let self else { return }
            if macro.startDelaySeconds > 0 {
                self.nextRunAt = Date().addingTimeInterval(macro.startDelaySeconds)
                try? await Task.sleep(for: .seconds(macro.startDelaySeconds))
            }
            for r in 0..<max(1, macro.repeatCount) {
                guard !Task.isCancelled else { break }
                self.round = r
                self.nextRunAt = nil
                for (i, step) in macro.steps.enumerated() {
                    guard !Task.isCancelled else { break }
                    self.stepIndex = i
                    for _ in 0..<max(1, step.presses) {
                        await self.tx.send(step.signal)
                    }
                    try? await Task.sleep(for: .milliseconds(step.delayAfterMs))
                }
                if r < macro.repeatCount - 1 && macro.repeatEverySeconds > 0 {
                    self.nextRunAt = Date().addingTimeInterval(macro.repeatEverySeconds)
                    try? await Task.sleep(for: .seconds(macro.repeatEverySeconds))
                }
            }
            if self.running == macro.id { self.running = nil }
            self.nextRunAt = nil
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        if running != nil { tx.cancelPlayback() }
        running = nil
        nextRunAt = nil
    }
}
