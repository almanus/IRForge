import Foundation

/// "Send half, ask, keep the half that worked" search over candidate codes.
///
/// Splits by likelihood rather than count: when a brand is chosen its codes weigh more, so the
/// likely codes are isolated in fewer rounds. Pure logic so it can be unit tested.
struct HalvingSearch {
    struct Item: Hashable {
        let id: Int
        let weight: Double
    }

    enum Answer {
        case reacted          // the device did the expected thing
        case reactedWrongly   // something happened, but not the expected thing
        case nothing
    }

    private(set) var remaining: [Item]
    private(set) var batch: [Item] = []
    private(set) var rounds = 0
    /// True once any batch made the device do something other than the test action:
    /// the right device family was hit even if the button was wrong.
    private(set) var sawWrongReaction = false
    private var history: [(remaining: [Item], batch: [Item], rounds: Int, wrong: Bool)] = []

    init(items: [Item]) {
        remaining = items.sorted { $0.weight > $1.weight }
    }

    var isFinished: Bool { remaining.count <= 1 }
    var found: Item? { remaining.count == 1 ? remaining[0] : nil }
    var canUndo: Bool { !history.isEmpty }

    /// Worst-case questions left with a plain 50/50 split.
    var questionsLeft: Int {
        remaining.count <= 1 ? 0 : Int(ceil(log2(Double(remaining.count))))
    }

    /// Picks the next batch to send: about half of the remaining likelihood,
    /// most likely codes first.
    mutating func nextBatch() -> [Item] {
        guard remaining.count > 1 else { batch = remaining; return batch }
        var a: [Item] = [], b: [Item] = []
        var wa = 0.0, wb = 0.0
        for item in remaining {   // sorted by weight, heaviest first
            if wa <= wb {
                a.append(item); wa += max(item.weight, 1e-9)
            } else {
                b.append(item); wb += max(item.weight, 1e-9)
            }
        }
        // Never send everything: a batch must leave something out to learn anything.
        if b.isEmpty, let last = a.popLast() { b.append(last) }
        batch = a
        return batch
    }

    mutating func answer(_ answer: Answer) {
        history.append((remaining, batch, rounds, sawWrongReaction))
        rounds += 1
        switch answer {
        case .reacted, .reactedWrongly:
            if answer == .reactedWrongly { sawWrongReaction = true }
            remaining = batch
        case .nothing:
            let sent = Set(batch)
            remaining = remaining.filter { !sent.contains($0) }
        }
        batch = []
    }

    mutating func undo() {
        guard let last = history.popLast() else { return }
        remaining = last.remaining
        batch = last.batch
        rounds = last.rounds
        sawWrongReaction = last.wrong
    }
}
