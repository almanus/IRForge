import Foundation

/// One IR code as timings: microseconds, alternating mark/space, starting with a mark and
/// ending with the gap that must follow the frame.
struct IRSignal: Codable, Hashable {
    var carrier: Int
    var frame: [Int]
    var repeats: Int = 1
    /// What to send while a button is held. nil means "resend the frame".
    var repeatFrame: [Int]? = nil

    /// Timings for one button press (the frame sent `repeats` times).
    var pressTimings: [Int] {
        Array(repeating: frame, count: max(1, repeats)).flatMap { $0 }
    }

    var holdTimings: [Int] { repeatFrame ?? frame }

    /// Press duration in microseconds.
    var duration: Int { frame.reduce(0, +) * max(1, repeats) }
}

/// LEB128-style unsigned varints, the format timings are stored in inside codes.sqlite.
enum Varint {
    static func decode(_ bytes: UnsafeRawBufferPointer) -> [Int] {
        var out: [Int] = []
        var value = 0
        var shift = 0
        for byte in bytes {
            value |= Int(byte & 0x7F) << shift
            if byte & 0x80 != 0 {
                shift += 7
            } else {
                out.append(value)
                value = 0
                shift = 0
            }
        }
        return out
    }

    static func decode(_ data: Data) -> [Int] {
        data.withUnsafeBytes { decode($0) }
    }

    static func encode(_ values: [Int]) -> Data {
        var out = Data()
        for v in values {
            var v = max(0, v)
            repeat {
                var byte = UInt8(v & 0x7F)
                v >>= 7
                if v != 0 { byte |= 0x80 }
                out.append(byte)
            } while v != 0
        }
        return out
    }
}
