import Foundation
import SQLite3

enum DeviceCategory: String, CaseIterable, Identifiable, Codable {
    case tv, projector, soundbar, speaker, receiver, settop, player, fan, lighting, climate, camera, toy, other
    var id: String { rawValue }

    var title: String {
        switch self {
        case .tv: return "TV"
        case .projector: return "Projector"
        case .soundbar: return "Soundbar"
        case .speaker: return "Speaker"
        case .receiver: return "AV receiver / amp"
        case .settop: return "Set-top / streaming box"
        case .player: return "Blu-ray / DVD / CD"
        case .fan: return "Fan"
        case .lighting: return "Lights"
        case .climate: return "Heater / purifier"
        case .camera: return "Camera"
        case .toy: return "Toy"
        case .other: return "Other"
        }
    }

    var symbol: String {
        switch self {
        case .tv: return "tv"
        case .projector: return "videoprojector"
        case .soundbar: return "hifispeaker"
        case .speaker: return "speaker.wave.2"
        case .receiver: return "hifireceiver"
        case .settop: return "tv.and.mediabox"
        case .player: return "opticaldisc"
        case .fan: return "fan"
        case .lighting: return "lightbulb"
        case .climate: return "heater.vertical"
        case .camera: return "camera"
        case .toy: return "teddybear"
        case .other: return "questionmark.square"
        }
    }
}

struct Brand: Identifiable, Hashable {
    let id: Int
    let key: String
    let name: String
}

struct DBRemote: Identifiable, Hashable {
    let id: Int
    let category: DeviceCategory
    let brandID: Int
    let brand: String
    let model: String
    let comment: String
    let source: String
    var buttonCount: Int = 0

    /// irdb remotes are named "<device type> <device>,<subdevice>"; show that readably.
    var displayModel: String {
        guard source == "irdb",
              let r = model.range(of: #" (-?\d+),(-?\d+)$"#, options: .regularExpression) else { return model }
        let codes = model[r].dropFirst().split(separator: ",")
        let kind = model[..<r.lowerBound]
        return codes.last == "-1" ? "\(kind) · code set \(codes[0])" : "\(kind) · code set \(codes[0]).\(codes[1])"
    }
}

struct DBButton: Hashable {
    let signalID: Int
    let button: String   // canonical name, e.g. "power", "vol_up", "digit_3", "other"
    let label: String    // as written in the source file
}

/// One distinct code that a search can try.
struct Candidate: Identifiable, Hashable {
    let id: Int              // signal id
    let popularity: Int      // number of remotes that contain this code
    let brands: [String]
    let protocolName: String?
    let codeset: String?
    /// Protocol, address and command when the code is a known protocol.
    let code: IRCodeRef?

    var brandSummary: String {
        brands.prefix(3).joined(separator: ", ") + (brands.count > 3 ? " +\(brands.count - 3)" : "")
    }
}

/// Read-only access to the bundled codes.sqlite.
final class CodeDatabase {
    private var db: OpaquePointer?
    private var signalCache: [Int: IRSignal] = [:]
    private let lock = NSLock()

    let brands: [Brand]
    let remotes: [DBRemote]
    let sources: String

    init?(url: URL) {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            sqlite3_close(handle)
            return nil
        }
        db = handle
        var brands: [Brand] = []
        Self.rows(handle, "SELECT id, key, name FROM brands ORDER BY name COLLATE NOCASE") { s in
            brands.append(Brand(id: s.int(0), key: s.text(1), name: s.text(2)))
        }
        let names = Dictionary(uniqueKeysWithValues: brands.map { ($0.id, $0.name) })
        var remotes: [DBRemote] = []
        Self.rows(handle, "SELECT id, category, brand_id, model, comment, source, button_count FROM remotes") { s in
            remotes.append(DBRemote(id: s.int(0), category: DeviceCategory(rawValue: s.text(1)) ?? .other,
                                    brandID: s.int(2), brand: names[s.int(2)] ?? "?", model: s.text(3),
                                    comment: s.text(4), source: s.text(5), buttonCount: s.int(6)))
        }
        var sources = ""
        Self.rows(handle, "SELECT value FROM meta WHERE key = 'sources'") { sources = $0.text(0) }
        self.brands = brands
        self.remotes = remotes
        self.sources = sources
    }

    deinit { sqlite3_close(db) }

    static func bundled() -> CodeDatabase? {
        guard let url = Bundle.main.url(forResource: "codes", withExtension: "sqlite") else { return nil }
        return CodeDatabase(url: url)
    }

    // MARK: Queries

    private static let candidateColumns =
        "s.id, COUNT(DISTINCT b.remote_id), GROUP_CONCAT(DISTINCT br.name), s.protocol, s.codeset, s.address, s.command"

    private static func candidate(_ s: Row) -> Candidate {
        let proto: String? = s.isNull(3) ? nil : s.text(3)
        var code: IRCodeRef?
        if let proto, IRProtocols.supported.contains(proto), !s.isNull(5), !s.isNull(6) {
            code = IRCodeRef(protocolName: proto, address: s.int(5), command: s.int(6))
        }
        return Candidate(id: s.int(0), popularity: s.int(1),
                         brands: s.text(2).split(separator: ",").map(String.init),
                         protocolName: proto, codeset: s.isNull(4) ? nil : s.text(4), code: code)
    }

    /// Protocol parameters of a database code, when it is a known protocol.
    func code(of signalID: Int) -> IRCodeRef? {
        var out: IRCodeRef?
        Self.rows(db, "SELECT protocol, address, command FROM signals WHERE id = ?", [signalID]) { s in
            guard !s.isNull(0), !s.isNull(1), !s.isNull(2), IRProtocols.supported.contains(s.text(0)) else { return }
            out = IRCodeRef(protocolName: s.text(0), address: s.int(1), command: s.int(2))
        }
        return out
    }

    /// Distinct codes for `button` among remotes of the given categories, most common first.
    func candidates(buttons: [String], categories: [DeviceCategory], brandID: Int? = nil) -> [Candidate] {
        let buttonList = buttons.map { _ in "?" }.joined(separator: ",")
        let categoryList = categories.map { _ in "?" }.joined(separator: ",")
        var sql = """
            SELECT \(Self.candidateColumns)
            FROM buttons b
            JOIN remotes r ON r.id = b.remote_id
            JOIN signals s ON s.id = b.signal_id
            JOIN brands br ON br.id = r.brand_id
            WHERE b.button IN (\(buttonList)) AND r.category IN (\(categoryList))
            """
        var args: [Any] = buttons + categories.map(\.rawValue)
        if let brandID {
            sql += " AND r.brand_id = ?"
            args.append(brandID)
        }
        sql += " GROUP BY s.id ORDER BY 2 DESC, s.id"
        var out: [Candidate] = []
        Self.rows(db, sql, args) { s in
            out.append(Self.candidate(s))
        }
        return out
    }

    /// Distinct codes for `button` within specific remotes (e.g. model lookup results).
    func candidates(buttons: [String], remoteIDs: [Int]) -> [Candidate] {
        guard !remoteIDs.isEmpty else { return [] }
        let buttonList = buttons.map { _ in "?" }.joined(separator: ",")
        let remoteList = remoteIDs.map { _ in "?" }.joined(separator: ",")
        let sql = """
            SELECT \(Self.candidateColumns)
            FROM buttons b
            JOIN remotes r ON r.id = b.remote_id
            JOIN signals s ON s.id = b.signal_id
            JOIN brands br ON br.id = r.brand_id
            WHERE b.button IN (\(buttonList)) AND b.remote_id IN (\(remoteList))
            GROUP BY s.id ORDER BY 2 DESC, s.id
            """
        var out: [Candidate] = []
        Self.rows(db, sql, buttons.map { $0 as Any } + remoteIDs.map { $0 as Any }) { s in
            out.append(Self.candidate(s))
        }
        return out
    }

    /// Remotes that contain the given code.
    func remotes(containing signalID: Int) -> [Int] {
        var out: [Int] = []
        Self.rows(db, "SELECT DISTINCT remote_id FROM buttons WHERE signal_id = ?", [signalID]) { out.append($0.int(0)) }
        return out
    }

    func codeset(of signalID: Int) -> String? {
        var out: String?
        Self.rows(db, "SELECT codeset FROM signals WHERE id = ?", [signalID]) { s in
            out = s.isNull(0) ? nil : s.text(0)
        }
        return out
    }

    struct AssembledButton: Hashable {
        let button: String
        let label: String
        let signalID: Int
        let votes: Int
    }

    /// Builds a full remote around one working code: every remote containing that code
    /// votes for the code behind each button, restricted to the same protocol + address.
    func assembleRemote(around signalID: Int) -> [AssembledButton] {
        let remoteIDs = remotes(containing: signalID)
        guard !remoteIDs.isEmpty else { return [] }
        let codeset = self.codeset(of: signalID)
        let list = remoteIDs.map { _ in "?" }.joined(separator: ",")
        var sql = """
            SELECT b.button, b.label, b.signal_id, COUNT(DISTINCT b.remote_id) AS votes
            FROM buttons b JOIN signals s ON s.id = b.signal_id
            WHERE b.remote_id IN (\(list))
            """
        var args: [Any] = remoteIDs
        if let codeset {
            sql += " AND s.codeset = ?"
            args.append(codeset)
        }
        sql += " GROUP BY b.button, UPPER(b.label), b.signal_id ORDER BY votes DESC"
        var best: [String: AssembledButton] = [:]
        var order: [String] = []
        Self.rows(db, sql, args) { s in
            let button = s.text(0), label = s.text(1)
            let key = button == "other" ? "other:" + label.uppercased() : button
            if best[key] == nil {
                best[key] = AssembledButton(button: button, label: label, signalID: s.int(2), votes: s.int(3))
                order.append(key)
            }
        }
        // One button per code: drop "other" labels that duplicate a recognised button.
        var seenSignals = Set<Int>()
        var out: [AssembledButton] = []
        for key in order.sorted(by: { !$0.hasPrefix("other:") && $1.hasPrefix("other:") }) {
            guard let b = best[key], seenSignals.insert(b.signalID).inserted else { continue }
            out.append(b)
        }
        if out.isEmpty, codeset != nil {
            // Fallback when the code has no codeset siblings: use the biggest remote that has it.
            let biggest = remoteIDs.max { buttons(remote: $0).count < buttons(remote: $1).count }
            if let biggest {
                out = buttons(remote: biggest).map {
                    AssembledButton(button: $0.button, label: $0.label, signalID: $0.signalID, votes: 1)
                }
            }
        }
        return out
    }

    // MARK: SQLite plumbing

    struct Row {
        let stmt: OpaquePointer?
        func int(_ i: Int32) -> Int { Int(sqlite3_column_int64(stmt, i)) }
        func text(_ i: Int32) -> String {
            guard let c = sqlite3_column_text(stmt, i) else { return "" }
            return String(cString: c)
        }
        func isNull(_ i: Int32) -> Bool { sqlite3_column_type(stmt, i) == SQLITE_NULL }
        func varints(_ i: Int32) -> [Int] {
            let n = Int(sqlite3_column_bytes(stmt, i))
            guard n > 0, let p = sqlite3_column_blob(stmt, i) else { return [] }
            return Varint.decode(UnsafeRawBufferPointer(start: p, count: n))
        }
    }

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private static func rows(_ db: OpaquePointer?, _ sql: String, _ args: [Any] = [], _ each: (Row) -> Void) {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        for (i, arg) in args.enumerated() {
            let idx = Int32(i + 1)
            switch arg {
            case let v as Int: sqlite3_bind_int64(stmt, idx, Int64(v))
            case let v as String: sqlite3_bind_text(stmt, idx, v, -1, transient)
            default: sqlite3_bind_null(stmt, idx)
            }
        }
        while sqlite3_step(stmt) == SQLITE_ROW {
            each(Row(stmt: stmt))
        }
    }
}
