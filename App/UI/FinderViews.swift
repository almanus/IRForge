import SwiftUI

// MARK: - Halving search

struct HalvingScreen: View {
    enum Source { case scope(FinderScope), remotes([Int]) }

    let source: Source
    let category: DeviceCategory
    let button: TestButton
    @Environment(AppModel.self) private var app
    @Environment(IRTransmitter.self) private var tx
    @State private var model: HalvingModel?

    var body: some View {
        ScrollView {
            if let model {
                HalvingView(model: model).padding(20)
            } else {
                ProgressView().padding(40)
            }
        }
        .navigationTitle("Halving search")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            guard model == nil, let db = app.database else { return }
            switch source {
            case .scope(let scope):
                model = HalvingModel(candidates: scope.candidates(in: db), weights: scope.weight,
                                     category: category, button: button, db: db, tx: tx)
            case .remotes(let ids):
                var used = button
                var candidates = db.candidates(buttons: button.dbButtons, remoteIDs: ids)
                if candidates.isEmpty {
                    // These remotes may not have the test button; fall back to power.
                    used = .power
                    candidates = db.candidates(buttons: used.dbButtons, remoteIDs: ids)
                }
                model = HalvingModel(candidates: candidates, weights: { Double(max(1, $0.popularity)) },
                                     category: category, button: used, db: db, tx: tx)
            }
        }
        .onDisappear { model?.cancel() }
    }
}

struct HalvingView: View {
    let model: HalvingModel
    @Environment(IRTransmitter.self) private var tx

    var body: some View {
        VStack(spacing: 18) {
            VolumeWarning()
            switch model.phase {
            case .ready:
                Instructions(category: model.scopeCategory, button: model.button)
                BigButton(title: "Send codes", symbol: "dot.radiowaves.right", color: .accentColor) {
                    Task { await model.sendBatch() }
                }
                .disabled(!tx.dongleConnected && !tx.allowWithoutDongle)
            case .sending:
                VStack(spacing: 10) {
                    ProgressView(value: Double(model.sentCount), total: Double(max(1, model.batchCount)))
                    Text("Sending \(model.sentCount) of \(model.batchCount)… keep pointing at the \(model.scopeCategory.title).")
                        .font(.callout).multilineTextAlignment(.center)
                    Button("Cancel", role: .cancel) { model.cancel() }
                }
            case .asking:
                Text("Did the \(model.scopeCategory.title) react?").font(.title2.bold()).multilineTextAlignment(.center)
                Text(model.button.hint).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                BigButton(title: "Yes, it did", symbol: "checkmark", color: .green) {
                    Task { await model.answer(.reacted) }
                }
                BigButton(title: "Something else happened", symbol: "questionmark", color: .orange) {
                    Task { await model.answer(.reactedWrongly) }
                }
                BigButton(title: "Nothing happened", symbol: "xmark", color: .red) {
                    Task { await model.answer(.nothing) }
                }
                HStack {
                    Button("Send again") { Task { await model.sendBatch() } }
                    if model.search.canUndo {
                        Spacer()
                        Button("Undo last answer") { model.undo() }
                    }
                }
                .font(.callout)
            case .confirming:
                Text("Down to one code").font(.title2.bold())
                Text("It was just sent on its own. Did it work?").foregroundStyle(.secondary)
                BigButton(title: "Yes, that's the one", symbol: "checkmark", color: .green) { model.confirm(true) }
                BigButton(title: "No", symbol: "xmark", color: .red) { model.confirm(false) }
                Button("Send it again") { Task { await model.sendFound() } }
            case .found:
                if let found = model.found {
                    FoundView(candidate: found, category: model.scopeCategory,
                              wrongButton: model.search.sawWrongReaction)
                }
            case .notFound:
                ContentUnavailableView {
                    Label("No match", systemImage: "questionmark.circle")
                } description: {
                    Text("None of these codes worked. Try another device type or brand, a different test button, or a brute force run.")
                }
                if model.search.canUndo {
                    Button("Undo last answer") { model.undo() }
                }
            }
            if model.phase != .found && model.phase != .notFound {
                Text("\(model.remainingCount) codes left · about \(model.search.questionsLeft) more questions")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

struct Instructions: View {
    let category: DeviceCategory
    let button: TestButton

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: category.symbol).font(.system(size: 44)).foregroundStyle(.tint)
            Text("Point the top of your phone at the \(category.title)")
                .font(.title3.bold()).multilineTextAlignment(.center)
            Text("The app sends a batch of \(button.title) codes, then asks whether anything happened. " +
                 "Make sure the \(category.title) is on (unless you're testing Power).")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
    }
}

struct BigButton: View {
    let title: String
    let symbol: String
    let color: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.headline)
                .frame(maxWidth: .infinity, minHeight: 50)
        }
        .buttonStyle(.borderedProminent)
        .tint(color)
    }
}

// MARK: - Found

struct FoundView: View {
    let candidate: Candidate
    let category: DeviceCategory
    var wrongButton = false
    @Environment(AppModel.self) private var app
    @Environment(IRTransmitter.self) private var tx
    @State private var draft: SavedRemote?

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "checkmark.seal.fill").font(.system(size: 56)).foregroundStyle(.green)
            Text("Found it!").font(.title.bold())
            Text("This code is used by \(candidate.brandSummary)\(candidate.protocolName.map { " (\($0))" } ?? "").")
                .multilineTextAlignment(.center).foregroundStyle(.secondary)
            if wrongButton {
                Text("It triggered a different button than expected, but that means the protocol is right. The full remote below should have the correct buttons.")
                    .font(.footnote).multilineTextAlignment(.center).foregroundStyle(.orange)
            }
            BigButton(title: "Build the full remote", symbol: "av.remote", color: .accentColor) {
                draft = app.assembledRemote(around: candidate, category: category)
            }
            Button("Send it again") {
                if let s = app.database?.signal(candidate.id) { Task { await tx.send(s) } }
            }
        }
        .navigationDestination(item: $draft) { RemotePreview(remote: $0) }
    }
}

// MARK: - Brute force

struct BruteForceScreen: View {
    let scope: FinderScope
    let sweep: Bool
    @Environment(AppModel.self) private var app
    @Environment(IRTransmitter.self) private var tx
    @State private var model: BruteForceModel?

    var body: some View {
        ScrollView {
            if let model {
                BruteForceView(model: model).padding(20)
            } else {
                ProgressView().padding(40)
            }
        }
        .navigationTitle(sweep ? "Power sweep" : "Brute force")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            guard model == nil, let db = app.database else { return }
            // Most likely codes first: chosen brand, then by how many remotes use the code.
            let ordered = scope.candidates(in: db).sorted { scope.weight($0) > scope.weight($1) }
            model = BruteForceModel(candidates: ordered, category: scope.category, button: scope.button,
                                    sweep: sweep, db: db, tx: tx)
        }
        .onDisappear { model?.stop() }
    }
}

struct BruteForceView: View {
    let model: BruteForceModel
    @Environment(IRTransmitter.self) private var tx

    var body: some View {
        VStack(spacing: 18) {
            VolumeWarning()
            switch model.phase {
            case .ready:
                Instructions(category: model.category, button: model.button)
                Text(model.sweep
                     ? "All \(model.candidates.count) power codes will be sent back to back."
                     : "\(model.candidates.count) codes, most common first. Tap “It reacted!” the moment anything happens.")
                    .font(.callout).multilineTextAlignment(.center)
                BigButton(title: "Start", symbol: "play.fill", color: .accentColor) {
                    Task { await model.start() }
                }
                .disabled(!tx.dongleConnected && !tx.allowWithoutDongle)
            case .running:
                VStack(spacing: 6) {
                    Text("Code \(model.position + 1) of \(model.candidates.count)")
                        .font(.title2.monospacedDigit().bold())
                    if let c = model.current {
                        Text(c.brandSummary).font(.callout).foregroundStyle(.secondary)
                    }
                    ProgressView(value: Double(model.position + 1), total: Double(max(1, model.candidates.count)))
                }
                if !model.sweep {
                    Button { model.reacted() } label: {
                        Text("It reacted!")
                            .font(.title.bold())
                            .frame(maxWidth: .infinity, minHeight: 140)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                }
                Button("Stop", role: .cancel) { model.stop() }
            case .narrowing:
                if let n = model.narrowing {
                    Text("Got it. Narrowing down the last \(n.candidates.count) codes.")
                        .font(.headline).multilineTextAlignment(.center)
                    HalvingView(model: n)
                    if n.phase != .found {
                        Button("False alarm, keep going") { Task { await model.resume() } }
                    }
                }
            case .exhausted:
                ContentUnavailableView {
                    Label("Went through all \(model.candidates.count) codes", systemImage: "flag.checkered")
                } description: {
                    Text("Nothing reacted? Try a different test button or device type, or look up the model.")
                }
                Button("Start over") { Task { await model.start() } }
            case .sweepDone:
                ContentUnavailableView("Sweep finished", systemImage: "checkmark.circle",
                                       description: Text("Sent \(model.candidates.count) power codes."))
                Button("Run again") { Task { await model.start() } }
            }
        }
        .frame(maxWidth: .infinity)
    }
}
