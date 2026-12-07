import Foundation

/// How IR timings are turned into audio for an audio-driven IR dongle.
///
/// Audio IR blasters drive their LED straight from the DAC output. A 48 kHz output cannot
/// produce a 38 kHz tone, so the classic trick is a tone at half the carrier: with two LEDs
/// wired anti-parallel between left and right (driven in antiphase), one LED lights on each
/// half-cycle, which flashes at the full carrier frequency.
struct WaveformSettings: Codable, Equatable {
    enum Mode: String, Codable, CaseIterable, Identifiable {
        case stereoAntiphase, stereoSame, leftOnly, fullCarrier
        var id: String { rawValue }

        var title: String {
            switch self {
            case .stereoAntiphase: return "Half carrier, stereo antiphase"
            case .stereoSame: return "Half carrier, both channels"
            case .leftOnly: return "Half carrier, left only"
            case .fullCarrier: return "Full carrier (96 kHz)"
            }
        }
    }

    var mode: Mode = .stereoAntiphase
    var amplitude: Double = 1.0
    var square = false
    var invert = false
    /// Forces one carrier for every code (0 = use each code's own carrier).
    var carrierOverride = 0
    /// Extra silence added after every code in sequences (brute force / search), in ms.
    var interCodeGapMs = 40

    private static let key = "waveformSettings"

    static func load() -> WaveformSettings {
        guard let data = UserDefaults.standard.data(forKey: key),
              let s = try? JSONDecoder().decode(WaveformSettings.self, from: data) else {
            return WaveformSettings()
        }
        return s
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }
}

enum WaveformSynth {
    struct Samples {
        var left: [Float]
        var right: [Float]
    }

    /// Renders timings (µs, mark first) into two channels at `sampleRate`.
    static func render(timings: [Int], carrier: Int, sampleRate: Double, settings: WaveformSettings) -> Samples {
        let carrierHz = Double(settings.carrierOverride > 0 ? settings.carrierOverride : carrier)
        let wanted = settings.mode == .fullCarrier ? carrierHz : carrierHz / 2
        let tone = min(wanted, sampleRate * 0.49)
        let increment = 2 * Double.pi * tone / sampleRate
        let amp = Float(max(0, min(1, settings.amplitude)))
        let sign: Float = settings.invert ? -1 : 1

        let totalUs = timings.reduce(0, +)
        let total = Int((Double(totalUs) * sampleRate / 1_000_000).rounded())
        var left = [Float](repeating: 0, count: total)
        var right = [Float](repeating: 0, count: total)

        var elapsedUs = 0
        var position = 0
        var on = true
        for t in timings {
            elapsedUs += t
            // Cumulative rounding keeps long codes from drifting.
            let end = min(total, Int((Double(elapsedUs) * sampleRate / 1_000_000).rounded()))
            if on && end > position {
                var phase = 0.0
                for i in position..<end {
                    var s = Float(sin(phase))
                    if settings.square { s = s >= 0 ? 1 : -1 }
                    s *= amp * sign
                    switch settings.mode {
                    case .stereoAntiphase, .fullCarrier:
                        left[i] = s
                        right[i] = -s
                    case .stereoSame:
                        left[i] = s
                        right[i] = s
                    case .leftOnly:
                        left[i] = s
                    }
                    phase += increment
                    if phase >= 2 * Double.pi { phase -= 2 * Double.pi }
                }
            }
            position = max(position, end)
            on.toggle()
        }
        return Samples(left: left, right: right)
    }
}
