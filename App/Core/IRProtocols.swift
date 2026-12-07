import Foundation

/// Encoders for the protocols used by Flipper Zero `.ir` files ("parsed" signals), plus Pronto.
/// Mirrors tools/irproto.py; Tests/IRForgeTests/golden.json keeps the two in sync.
enum IRProtocols {
    static let minGap = 20_000

    static let supported = ["NEC", "NECext", "NEC42", "NEC42ext", "Samsung32", "SIRC", "SIRC15",
                            "SIRC20", "RC5", "RC5X", "RC6", "Kaseikyo", "RCA", "Pioneer"]

    struct Builder {
        private(set) var d: [Int] = []

        @discardableResult mutating func mark(_ t: Int) -> Builder { add(t); return self }
        @discardableResult mutating func space(_ t: Int) -> Builder { add(-t); return self }

        private mutating func add(_ t: Int) {
            guard t != 0 else { return }
            if let last = d.last, (last > 0) == (t > 0) {
                d[d.count - 1] += t
            } else {
                d.append(t)
            }
        }

        mutating func pulseDistance(_ bits: [Int], mark m: Int, one: Int, zero: Int) {
            for b in bits {
                mark(m)
                space(b != 0 ? one : zero)
            }
        }

        func frame(period: Int = 0, gap: Int = 0) -> [Int] {
            var d = self.d
            while let first = d.first, first < 0 { d.removeFirst() }
            var trailing = 0
            if let last = d.last, last < 0 {
                trailing = -last
                d.removeLast()
            }
            let body = d.map { abs($0) }
            let total = body.reduce(0, +)
            return body + [max(trailing, gap, period > 0 ? period - total : 0, IRProtocols.minGap)]
        }
    }

    static func lsb(_ v: Int, _ n: Int) -> [Int] { (0..<n).map { (v >> $0) & 1 } }
    static func msb(_ v: Int, _ n: Int) -> [Int] { (0..<n).map { (v >> (n - 1 - $0)) & 1 } }
    static func bytesLSB(_ bs: [Int]) -> [Int] { bs.flatMap { lsb($0 & 0xFF, 8) } }
    static func inv(_ v: Int, _ bits: Int = 8) -> Int { ~v & ((1 << bits) - 1) }

    static func encode(protocol p: String, address: Int, command: Int) -> IRSignal? {
        switch p {
        case "NEC", "NECext":
            let bs = p == "NEC"
                ? [address, inv(address), command, inv(command)]
                : [address, address >> 8, command, command >> 8]
            var b = Builder()
            b.mark(9000); b.space(4500)
            b.pulseDistance(bytesLSB(bs), mark: 560, one: 1690, zero: 560)
            b.mark(560)
            return IRSignal(carrier: 38_000, frame: b.frame(period: 110_000), repeats: 1,
                            repeatFrame: necRepeat())
        case "NEC42", "NEC42ext":
            let v: Int
            if p == "NEC42" {
                v = (address & 0x1FFF) | (inv(address, 13) << 13) | ((command & 0xFF) << 26) | (inv(command) << 34)
            } else {
                v = (address & 0x3FFFFFF) | ((command & 0xFFFF) << 26)
            }
            var b = Builder()
            b.mark(9000); b.space(4500)
            b.pulseDistance(lsb(v, 42), mark: 560, one: 1690, zero: 560)
            b.mark(560)
            return IRSignal(carrier: 38_000, frame: b.frame(period: 110_000), repeats: 1,
                            repeatFrame: necRepeat())
        case "Samsung32":
            var b = Builder()
            b.mark(4500); b.space(4500)
            b.pulseDistance(bytesLSB([address, address, command, inv(command)]), mark: 550, one: 1650, zero: 550)
            b.mark(550)
            return IRSignal(carrier: 38_000, frame: b.frame(gap: 46_000))
        case "SIRC", "SIRC15", "SIRC20":
            let (n, mask) = p == "SIRC" ? (12, 0x1F) : p == "SIRC15" ? (15, 0xFF) : (20, 0x1FFF)
            return sony(lsb((command & 0x7F) | ((address & mask) << 7), n))
        case "RC5", "RC5X":
            return rc5(field: p == "RC5" ? 1 : 0, address: address & 0x1F, command: command & 0x3F)
        case "RC6":
            return rc6(address: address & 0xFF, command: command & 0xFF)
        case "Kaseikyo":
            let ident = (address >> 24) & 3
            let vendor = (address >> 8) & 0xFFFF
            let genre1 = (address >> 4) & 0xF
            let genre2 = address & 0xF
            let d0 = vendor & 0xFF, d1 = vendor >> 8
            var par = d0 ^ d1
            par = (par & 0xF) ^ (par >> 4)
            let d2 = (par & 0xF) | (genre1 << 4)
            let d3 = (genre2 & 0xF) | ((command & 0xF) << 4)
            let d4 = ((ident << 6) | ((command >> 4) & 0x3F)) & 0xFF
            let d5 = d2 ^ d3 ^ d4
            var b = Builder()
            b.mark(3456); b.space(1728)
            b.pulseDistance(bytesLSB([d0, d1, d2, d3, d4, d5]), mark: 432, one: 1296, zero: 432)
            b.mark(432)
            return IRSignal(carrier: 38_000, frame: b.frame(period: 130_000))
        case "RCA":
            let v = (address & 0xF) | ((command & 0xFF) << 4) | (inv(address, 4) << 12) | (inv(command) << 16)
            var b = Builder()
            b.mark(4000); b.space(4000)
            b.pulseDistance(lsb(v, 24), mark: 500, one: 2000, zero: 1000)
            b.mark(500)
            return IRSignal(carrier: 38_000, frame: b.frame(gap: 8_000))
        case "Pioneer":
            var b = Builder()
            b.mark(8500); b.space(4225)
            b.pulseDistance(bytesLSB([address, inv(address), command, inv(command)]), mark: 500, one: 1500, zero: 500)
            b.mark(500)
            return IRSignal(carrier: 40_000, frame: b.frame(gap: 26_000), repeats: 2)
        default:
            return nil
        }
    }

    private static func necRepeat() -> [Int] {
        var r = Builder()
        r.mark(9000); r.space(2250); r.mark(560)
        return r.frame(period: 110_000)
    }

    private static func sony(_ bits: [Int]) -> IRSignal {
        var b = Builder()
        b.mark(2400); b.space(600)
        for (i, bit) in bits.enumerated() {
            b.mark(bit != 0 ? 1200 : 600)
            if i < bits.count - 1 { b.space(600) }
        }
        return IRSignal(carrier: 40_000, frame: b.frame(period: 45_000), repeats: 3)
    }

    private static func rc5(field: Int, address: Int, command: Int) -> IRSignal {
        var b = Builder()
        for bit in [1, field, 0] + msb(address, 5) + msb(command, 6) {
            if bit != 0 { b.space(889); b.mark(889) } else { b.mark(889); b.space(889) }
        }
        return IRSignal(carrier: 36_000, frame: b.frame(period: 114_000))
    }

    private static func rc6(address: Int, command: Int) -> IRSignal {
        var b = Builder()
        b.mark(2666); b.space(889)
        func bit(_ v: Int, _ half: Int = 444) {
            if v != 0 { b.mark(half); b.space(half) } else { b.space(half); b.mark(half) }
        }
        bit(1)
        for m in [0, 0, 0] { bit(m) }
        bit(0, 889)
        for v in msb(address, 8) + msb(command, 8) { bit(v) }
        return IRSignal(carrier: 36_000, frame: b.frame(period: 107_000, gap: 2666))
    }

    /// Learned Pronto hex ("0000 006D ..."). Other Pronto formats return nil.
    static func pronto(_ text: String) -> IRSignal? {
        let words = text.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" })
            .compactMap { Int($0, radix: 16) }
        guard words.count >= 6, words[0] == 0, words[1] != 0 else { return nil }
        let periodUs = Double(words[1]) * 0.241246
        let n1 = words[2], n2 = words[3]
        let pairs = Array(words.dropFirst(4))
        guard pairs.count >= 2 * (n1 + n2) else { return nil }
        let seq = pairs.prefix(2 * (n1 + n2)).map { Int((Double($0) * periodUs).rounded()) }
        let once = Array(seq.prefix(2 * n1))
        let rep = Array(seq.dropFirst(2 * n1))
        var frame = once.isEmpty ? rep : once
        guard !frame.isEmpty else { return nil }
        frame[frame.count - 1] = max(frame[frame.count - 1], minGap)
        return IRSignal(carrier: Int((1_000_000 / periodUs).rounded()), frame: frame, repeats: 1,
                        repeatFrame: rep.isEmpty ? nil : rep)
    }
}
