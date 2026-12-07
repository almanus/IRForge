import Foundation

/// Reads and writes Flipper Zero `.ir` files.
enum FlipperFile {
    struct Entry {
        var name: String
        var signal: IRSignal
    }

    static func parse(_ text: String) -> [Entry] {
        var entries: [Entry] = []
        var block: [String: String] = [:]

        func flush() {
            defer { block = [:] }
            guard let name = block["name"], let type = block["type"] else { return }
            if type == "parsed",
               let proto = block["protocol"],
               let address = block["address"].map(littleEndian),
               let command = block["command"].map(littleEndian),
               let signal = IRProtocols.encode(protocol: proto, address: address, command: command) {
                entries.append(Entry(name: name, signal: signal))
            } else if type == "raw", let data = block["data"] {
                var timings = data.split(separator: " ").compactMap { Int($0) }
                guard !timings.isEmpty else { return }
                if timings.count % 2 == 1 { timings.append(IRProtocols.minGap) }
                timings[timings.count - 1] = max(timings[timings.count - 1], IRProtocols.minGap)
                let freq = block["frequency"].flatMap { Double($0) }.map { Int($0) } ?? 38_000
                entries.append(Entry(name: name, signal: IRSignal(carrier: freq, frame: timings)))
            }
        }

        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#") {
                if !block.isEmpty { flush() }
                continue
            }
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if key == "name", !block.isEmpty { flush() }
            block[key] = value
        }
        if !block.isEmpty { flush() }
        return entries
    }

    static func export(_ entries: [Entry], comment: String) -> String {
        var out = "Filetype: IR signals file\nVersion: 1\n#\n# \(comment)\n"
        for e in entries {
            out += "#\nname: \(e.name.replacingOccurrences(of: "\n", with: " "))\n"
            out += "type: raw\nfrequency: \(e.signal.carrier)\nduty_cycle: 0.330000\n"
            out += "data: " + e.signal.pressTimings.map(String.init).joined(separator: " ") + "\n"
        }
        return out
    }

    private static func littleEndian(_ hex: String) -> Int {
        hex.split(separator: " ").enumerated().reduce(0) { acc, item in
            acc | ((Int(item.element, radix: 16) ?? 0) << (8 * item.offset))
        }
    }
}
