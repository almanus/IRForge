import Foundation

/// Fuzzy brand + model lookup over the remotes in the code database.
///
/// Understands queries like "samsung tv", "samsng" (typo), "sam" (still typing), "KD-65X85J"
/// (brand inferred from the model prefix), "hisense 55" and remote model numbers ("BN59-01315A").
/// tools/search_check.py mirrors this file so ranking can be checked against the real database.
struct ModelSearch {
    struct Result: Identifiable, Hashable {
        enum Match: Int, Comparable {
            case brandOnly, partial, family, contains, exact
            static func < (a: Match, b: Match) -> Bool { a.rawValue < b.rawValue }

            var title: String {
                switch self {
                case .exact: return "Exact model"
                case .contains: return "Close matches"
                case .family: return "Same model family"
                case .partial: return "Similar models"
                case .brandOnly: return "Popular remotes from this brand"
                }
            }
        }

        let remote: DBRemote
        let match: Match
        let score: Double
        var id: Int { remote.id }
    }

    struct Parsed: Equatable {
        var brandIDs: Set<Int> = []
        var category: DeviceCategory?
        var modelTokens: [String] = []
        var brandGuessed = false
    }

    static let categoryWords: [String: DeviceCategory?] = [
        "tv": .tv, "tvs": .tv, "television": .tv, "telly": .tv, "monitor": .tv, "fernseher": .tv,
        "projector": .projector, "beamer": .projector, "soundbar": .soundbar, "speaker": .speaker,
        "speakers": .speaker, "receiver": .receiver, "amp": .receiver, "amplifier": .receiver, "avr": .receiver,
        "box": .settop, "stb": .settop, "cable": .settop, "satellite": .settop, "streamer": .settop,
        "dvd": .player, "bluray": .player, "blu-ray": .player, "player": .player, "vcr": .player, "cd": .player,
        "fan": .fan, "light": .lighting, "lights": .lighting, "lamp": .lighting, "heater": .climate,
        "purifier": .climate, "humidifier": .climate, "camera": .camera, "remote": nil, "control": nil,
    ]

    /// Model-number prefixes that identify a brand on their own.
    static let prefixBrands: [String: String] = [
        "QN": "samsung", "UN": "samsung", "UE": "samsung", "GQ": "samsung", "BN59": "samsung",
        "KD": "sony", "KDL": "sony", "XR": "sony", "XBR": "sony", "OLED": "lg", "AKB": "lg",
    ]

    let remotes: [DBRemote]
    private let brandsByKey: [String: Set<Int>]
    private let brandRank: [String]          // brand keys, most remotes first
    private let modelKeys: [String]
    private let familyKeys: [String]
    private let commentKeys: [String]

    init(remotes: [DBRemote]) {
        self.remotes = remotes
        var byKey: [String: Set<Int>] = [:]
        var counts: [String: Int] = [:]
        for r in remotes {
            let key = Self.alnum(r.brand).lowercased()
            byKey[key, default: []].insert(r.brandID)
            counts[key, default: 0] += 1
        }
        brandsByKey = byKey
        brandRank = counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map(\.key)
        modelKeys = remotes.map { Self.alnum($0.model) }
        familyKeys = remotes.map { Self.family($0.model) }
        commentKeys = remotes.map { Self.alnum($0.comment) }
    }

    // MARK: Normalisation

    /// Uppercase ASCII letters and digits only: "UN-55 tu7000" -> "UN55TU7000".
    static func alnum(_ s: String) -> String {
        var out = String.UnicodeScalarView()
        for u in s.uppercased().unicodeScalars where u.isASCII && CharacterSet.alphanumerics.contains(u) {
            out.append(u)
        }
        return String(out)
    }

    /// Strips the screen size and region suffix so related models compare equal:
    /// "55UN7300AUD" -> "UN7300", "UN55TU7000FXZA" -> "UNTU7000", "KD-65X85J" -> "KDX85".
    static func family(_ model: String) -> String {
        var s = alnum(model)
        if let r = s.range(of: #"^[0-9]{2}(?=[A-Z])"#, options: .regularExpression) {
            s.removeSubrange(r)
        } else if let r = s.range(of: #"^[A-Z]{2,4}[0-9]{2}(?=[A-Z])"#, options: .regularExpression) {
            let prefix = String(s[r].dropLast(2))
            s.replaceSubrange(r, with: prefix)
        }
        if let r = s.range(of: #"(?<=[0-9])[A-Z]{1,4}$"#, options: .regularExpression) {
            s.removeSubrange(r)
        }
        return s
    }

    static func editDistance(_ a: String, _ b: String, cap: Int) -> Int {
        let a = Array(a), b = Array(b)
        if abs(a.count - b.count) > cap { return cap + 1 }
        if a.isEmpty || b.isEmpty { return max(a.count, b.count) }
        var prev = Array(0...b.count)
        for i in 1...a.count {
            var cur = [i] + Array(repeating: 0, count: b.count)
            for j in 1...b.count {
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            if (cur.min() ?? 0) > cap { return cap + 1 }
            prev = cur
        }
        return prev[b.count]
    }

    // MARK: Parsing

    func parse(_ query: String) -> Parsed {
        let tokens = query.split(whereSeparator: { $0 == " " || $0 == "," || $0 == "/" || $0 == "\n" })
            .map(String.init)
        var p = Parsed()
        var used = Set<Int>()

        for (i, t) in tokens.enumerated() {
            let k = t.lowercased()
            if let cat = Self.categoryWords[k] {
                used.insert(i)
                if p.category == nil, let cat { p.category = cat }
            } else if k == "sound", i + 1 < tokens.count, tokens[i + 1].lowercased() == "bar" {
                used.formUnion([i, i + 1])
                if p.category == nil { p.category = .soundbar }
            }
        }

        // Exact brands, longest first ("bang olufsen", "bush tv").
        for length in stride(from: 3, through: 1, by: -1) where tokens.count >= length {
            for start in 0...(tokens.count - length) {
                let range = start..<(start + length)
                guard used.isDisjoint(with: range) else { continue }
                let key = Self.alnum(tokens[range].joined()).lowercased()
                if let ids = brandsByKey[key] {
                    p.brandIDs.formUnion(ids)
                    used.formUnion(range)
                }
            }
        }

        // No brand yet: allow a typo ("samsng") or a brand still being typed ("sam").
        if p.brandIDs.isEmpty {
            for (i, t) in tokens.enumerated() where !used.contains(i) {
                let k = Self.alnum(t).lowercased()
                guard k.count >= 3, k.allSatisfy(\.isLetter) else { continue }
                let cap = k.count <= 6 ? 1 : 2
                var best = brandRank.first { $0.hasPrefix(k) }
                if best == nil && k.count >= 4 {
                    best = brandRank.first { Self.editDistance(k, $0, cap: cap) <= cap }
                }
                if let best, let ids = brandsByKey[best] {
                    p.brandIDs.formUnion(ids)
                    used.insert(i)
                    p.brandGuessed = true
                }
            }
        }

        p.modelTokens = tokens.enumerated().filter { !used.contains($0.offset) }.map(\.element)
        return p
    }

    // MARK: Search

    func search(_ query: String, category explicitCategory: DeviceCategory? = nil, limit: Int = 60) -> [Result] {
        let p = parse(query)
        let category = explicitCategory ?? p.category
        let joined = p.modelTokens.joined()
        let q = Self.alnum(joined)
        let qFamily = Self.family(joined)
        let tokens = p.modelTokens.map { Self.alnum($0) }.filter { $0.count >= 3 }
        guard !q.isEmpty || !p.brandIDs.isEmpty || category != nil else { return [] }

        // A model like "KD-65X85J" names its brand even when the query doesn't.
        var inferred = Set<Int>()
        if p.brandIDs.isEmpty, let alpha = q.range(of: "^[A-Z]+", options: .regularExpression) {
            let letters = String(q[alpha])
            for n in [4, 3, 2] where letters.count >= n {
                if let brand = Self.prefixBrands[String(letters.prefix(n))] {
                    inferred = brandsByKey[brand] ?? []
                    break
                }
            }
        }

        var results: [(result: Result, index: Int)] = []
        for (i, r) in remotes.enumerated() {
            if let category, r.category != category, r.category != .other { continue }
            let brandMatches = p.brandIDs.contains(r.brandID)
            if !p.brandIDs.isEmpty && !brandMatches { continue }

            var (score, match) = self.score(i, q, qFamily, brandMatches)
            if tokens.count > 1 {
                for t in tokens {
                    let (s2, m2) = self.score(i, t, Self.family(t), brandMatches)
                    if s2 * 0.9 > score {
                        score = s2 * 0.9
                        match = m2
                    }
                }
            }
            let listAll = q.isEmpty && p.brandIDs.isEmpty
            if match == nil && (brandMatches || inferred.contains(r.brandID) || listAll) {
                match = .brandOnly
                let relevant: Double = r.category == (category ?? .tv) ? 1 : 0
                score = 1 + relevant + Double(min(r.buttonCount, 60)) / 100
            }
            guard let match else { continue }
            if brandMatches { score += 5 }
            if inferred.contains(r.brandID) { score += 3 }
            if category != nil && r.category == .other { score -= 3 }
            results.append((Result(remote: r, match: match, score: score), i))
        }

        results.sort { a, b in
            if a.result.score != b.result.score { return a.result.score > b.result.score }
            if a.result.remote.buttonCount != b.result.remote.buttonCount {
                return a.result.remote.buttonCount > b.result.remote.buttonCount
            }
            return a.result.remote.model < b.result.remote.model
        }
        // The same model often appears in several sources; keep the best copy.
        var seen = Set<String>()
        var out: [Result] = []
        for item in results {
            guard seen.insert("\(item.result.remote.brandID)|\(modelKeys[item.index])").inserted else { continue }
            out.append(item.result)
            if out.count >= limit { break }
        }
        return out
    }

    private func score(_ i: Int, _ q: String, _ qFamily: String, _ brandMatches: Bool) -> (Double, Result.Match?) {
        guard !q.isEmpty else { return (0, nil) }
        let m = modelKeys[i]
        if m == q { return (100, .exact) }
        var best = 0.0
        if q.count >= 2 && m.hasPrefix(q) { best = max(best, min(95, 50 + 3 * Double(q.count))) }
        if q.count >= 3 && m.contains(q) { best = max(best, max(45, 80 * Double(q.count) / Double(m.count))) }
        if m.count >= 4 && q.contains(m) { best = max(best, max(45, 80 * Double(m.count) / Double(q.count))) }
        if best > 0 { return (best, .contains) }
        if qFamily.count >= 3 && familyKeys[i] == qFamily { return (70, .family) }
        if q.count >= 4 && commentKeys[i].contains(q) { return (55, .contains) }
        let common = zip(m, q).prefix { $0 == $1 }.count
        if common >= 4 { return (30 + Double(common), .partial) }
        if common >= 2 && brandMatches { return (10 + Double(common), .partial) }
        return (0, nil)
    }
}
