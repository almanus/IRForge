import Foundation

/// A code in protocol terms (as in Flipper `.ir` "parsed" signals).
struct IRCodeRef: Codable, Hashable {
    var protocolName: String
    var address: Int
    var command: Int

    var signal: IRSignal? { IRProtocols.encode(protocol: protocolName, address: address, command: command) }

    var addressHex: String { "0x" + String(address, radix: 16, uppercase: true) }
    var commandHex: String { "0x" + String(command, radix: 16, uppercase: true) }
    var summary: String { "\(protocolName) · \(addressHex) · \(commandHex)" }
}

/// One code a search can send, taken from the database.
struct TryItem: Identifiable, Hashable {
    let id: Int            // signal id in the database
    let title: String
    let detail: String
    let weight: Double
    let candidate: Candidate

    init(candidate c: Candidate, weight: Double) {
        id = c.id
        title = c.brandSummary
        detail = c.code?.summary ?? (c.protocolName ?? "Raw capture")
        self.weight = weight
        candidate = c
    }

    var code: IRCodeRef? { candidate.code }

    func signal(_ db: CodeDatabase?) -> IRSignal? { db?.signal(id) }
}

enum Durations {
    static func format(seconds: Double) -> String {
        if seconds < 90 { return "\(max(1, Int(seconds.rounded()))) s" }
        return "\(Int((seconds / 60).rounded())) min"
    }
}
