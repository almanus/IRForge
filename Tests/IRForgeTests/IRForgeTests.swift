import XCTest
@testable import IRForge

final class ProtocolTests: XCTestCase {
    private struct Golden: Decodable {
        struct Case: Decodable {
            let protocol_: String
            let address: Int
            let command: Int
            let carrier: Int
            let frame: [Int]
            let repeats: Int
            let repeat_frame: [Int]?

            enum CodingKeys: String, CodingKey {
                case protocol_ = "protocol", address, command, carrier, frame, repeats, repeat_frame
            }
        }
        struct Pronto: Decodable {
            let text: String
            let carrier: Int
            let frame: [Int]
            let repeat_frame: [Int]?
        }
        let flipper: [Case]
        let pronto: Pronto
    }

    private func golden() throws -> Golden {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "golden", withExtension: "json"))
        return try JSONDecoder().decode(Golden.self, from: Data(contentsOf: url))
    }

    /// The database is encoded by tools/irproto.py; imports use the Swift encoder. They must agree.
    func testSwiftEncoderMatchesPython() throws {
        for c in try golden().flipper {
            let s = try XCTUnwrap(IRProtocols.encode(protocol: c.protocol_, address: c.address, command: c.command),
                                  c.protocol_)
            XCTAssertEqual(s.carrier, c.carrier, c.protocol_)
            XCTAssertEqual(s.frame, c.frame, "\(c.protocol_) \(c.address) \(c.command)")
            XCTAssertEqual(s.repeats, c.repeats, c.protocol_)
            XCTAssertEqual(s.repeatFrame, c.repeat_frame, c.protocol_)
        }
    }

    func testPronto() throws {
        let p = try golden().pronto
        let s = try XCTUnwrap(IRProtocols.pronto(p.text))
        XCTAssertEqual(s.carrier, p.carrier)
        XCTAssertEqual(s.frame, p.frame)
        XCTAssertEqual(s.repeatFrame, p.repeat_frame)
    }

    func testVarintRoundTrip() {
        let values = [0, 1, 127, 128, 560, 9000, 110_000, 2_000_000]
        XCTAssertEqual(Varint.decode(Varint.encode(values)), values)
    }

    func testFlipperFileRoundTrip() {
        let text = """
        Filetype: IR signals file
        Version: 1
        #
        name: Power
        type: parsed
        protocol: Samsung32
        address: 07 00 00 00
        command: 02 00 00 00
        #
        name: Vol_up
        type: raw
        frequency: 38000
        duty_cycle: 0.330000
        data: 9000 4500 560 560 560 1690 560
        """
        let entries = FlipperFile.parse(text)
        XCTAssertEqual(entries.map(\.name), ["Power", "Vol_up"])
        XCTAssertEqual(entries[0].signal, IRProtocols.encode(protocol: "Samsung32", address: 7, command: 2))
        XCTAssertEqual(entries[1].signal.frame.count % 2, 0)
        let again = FlipperFile.parse(FlipperFile.export(entries, comment: "test"))
        XCTAssertEqual(again.map(\.signal.pressTimings), entries.map(\.signal.pressTimings))
    }
}

final class WaveformTests: XCTestCase {
    func testLengthAndAntiphase() {
        let s = WaveformSynth.render(timings: [1000, 1000], carrier: 38_000, sampleRate: 48_000,
                                     settings: WaveformSettings())
        XCTAssertEqual(s.left.count, 96)
        XCTAssertTrue(s.left[48...].allSatisfy { $0 == 0 }, "space must be silent")
        XCTAssertTrue(zip(s.left, s.right).allSatisfy { $0 == -$1 })
        XCTAssertGreaterThan(s.left[..<48].map(abs).max() ?? 0, 0.9)
    }

    func testToneIsHalfCarrier() {
        // 19 kHz at 48 kHz: count sign changes over one 10 ms mark.
        let s = WaveformSynth.render(timings: [10_000, 1_000], carrier: 38_000, sampleRate: 48_000,
                                     settings: WaveformSettings())
        let mark = Array(s.left[0..<480])
        let crossings = zip(mark, mark.dropFirst()).filter { ($0 < 0) != ($1 < 0) }.count
        XCTAssertEqual(Double(crossings) / 2 / 0.01, 19_000, accuracy: 600)
    }
}

final class HalvingSearchTests: XCTestCase {
    private func run(_ items: [HalvingSearch.Item], target: Int) -> (found: Int?, rounds: Int) {
        var search = HalvingSearch(items: items)
        while !search.isFinished {
            let batch = search.nextBatch()
            XCTAssertFalse(batch.isEmpty)
            XCTAssertLessThan(batch.count, search.remaining.count)
            search.answer(batch.contains { $0.id == target } ? .reacted : .nothing)
        }
        return (search.found?.id, search.rounds)
    }

    func testFindsEveryTargetInLog2Rounds() {
        let items = (0..<100).map { HalvingSearch.Item(id: $0, weight: 1) }
        for target in 0..<100 {
            let r = run(items, target: target)
            XCTAssertEqual(r.found, target)
            XCTAssertLessThanOrEqual(r.rounds, 7)
        }
    }

    func testLikelyCodesNeedFewerQuestions() {
        // One heavy item (a chosen brand) among 200: found in one or two questions.
        var items = (0..<200).map { HalvingSearch.Item(id: $0, weight: 1) }
        items[150] = HalvingSearch.Item(id: 150, weight: 500)
        XCTAssertLessThanOrEqual(run(items, target: 150).rounds, 2)
        XCTAssertEqual(run(items, target: 3).found, 3)
    }

    func testUndo() {
        var s = HalvingSearch(items: (0..<8).map { HalvingSearch.Item(id: $0, weight: 1) })
        _ = s.nextBatch()
        let before = s.remaining
        s.answer(.nothing)
        XCTAssertEqual(s.remaining.count, 4)
        s.undo()
        XCTAssertEqual(s.remaining, before)
        XCTAssertFalse(s.batch.isEmpty)
    }

    func testWrongReactionNarrowsLikeYes() {
        var s = HalvingSearch(items: (0..<8).map { HalvingSearch.Item(id: $0, weight: 1) })
        let batch = s.nextBatch()
        s.answer(.reactedWrongly)
        XCTAssertEqual(Set(s.remaining), Set(batch))
        XCTAssertTrue(s.sawWrongReaction)
    }
}

final class ModelSearchTests: XCTestCase {
    func testFamily() {
        XCTAssertEqual(ModelSearch.family("55UN7300AUD"), "UN7300")
        XCTAssertEqual(ModelSearch.family("UN55TU7000FXZA"), "UNTU7000")
        XCTAssertEqual(ModelSearch.family("KD-65X85J"), "KDX85")
        XCTAssertEqual(ModelSearch.family("BN59-01315A"), "BN5901315")
    }

    func testSearchRanksExactThenFamily() {
        let remotes = [
            DBRemote(id: 1, category: .tv, brandID: 1, brand: "LG", model: "65UN7300PUF", comment: "", source: ""),
            DBRemote(id: 2, category: .tv, brandID: 1, brand: "LG", model: "55UN7300AUD", comment: "", source: ""),
            DBRemote(id: 3, category: .tv, brandID: 2, brand: "Samsung", model: "UN55TU7000", comment: "", source: ""),
            DBRemote(id: 4, category: .tv, brandID: 1, brand: "LG", model: "AKB75095307", comment: "", source: ""),
        ]
        let search = ModelSearch(remotes: remotes)
        let r = search.search("lg 55UN7300AUD")
        XCTAssertEqual(r.first?.remote.id, 2)
        XCTAssertEqual(r.first?.match, .exact)
        XCTAssertTrue(r.contains { $0.remote.id == 1 && $0.match == .family })
        XCTAssertFalse(r.contains { $0.remote.id == 3 }, "brand filter")
        XCTAssertEqual(search.search("samsung").map(\.remote.id), [3])
        XCTAssertEqual(search.search("AKB75095307").first?.remote.id, 4)
    }

    func testButtonRoles() {
        XCTAssertEqual(ButtonRoles.role(for: "Vol_up"), "vol_up")
        XCTAssertEqual(ButtonRoles.role(for: "POWER"), "power")
        XCTAssertEqual(ButtonRoles.role(for: "KEY_5"), "digit_5")
        XCTAssertEqual(ButtonRoles.role(for: "Ch_prev"), "ch_down")
        XCTAssertEqual(ButtonRoles.role(for: "Netflix"), "netflix")
        XCTAssertEqual(ButtonRoles.role(for: "Picture mode"), "other")
    }
}
