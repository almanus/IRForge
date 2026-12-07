import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var app
    @Environment(IRTransmitter.self) private var tx

    var body: some View {
        @Bindable var tx = tx
        NavigationStack {
            Form {
                Section("IR dongle") {
                    LabeledContent("Status") {
                        Label(tx.dongleConnected ? "Connected" : "Not connected",
                              systemImage: tx.dongleConnected ? "checkmark.circle.fill" : "xmark.circle")
                            .foregroundStyle(tx.dongleConnected ? .green : .orange)
                    }
                    LabeledContent("Audio output", value: tx.outputName)
                    LabeledContent("Sample rate", value: "\(Int(tx.sampleRate)) Hz")
                    VStack(alignment: .leading) {
                        Text("Volume (keep at maximum)").font(.footnote).foregroundStyle(.secondary)
                        SystemVolumeSlider().frame(height: 30)
                    }
                    if let error = tx.lastError {
                        Text(error).font(.footnote).foregroundStyle(.red)
                    }
                }

                Section {
                    NavigationLink("Calibrate with your TV") { CalibrationView() }
                    Picker("Waveform", selection: binding(\.mode)) {
                        ForEach(WaveformSettings.Mode.allCases) { Text($0.title).tag($0) }
                    }
                    VStack(alignment: .leading) {
                        Text("Amplitude \(Int(tx.settings.amplitude * 100))%")
                        Slider(value: binding(\.amplitude), in: 0.2...1)
                    }
                    Toggle("Square wave", isOn: binding(\.square))
                    Toggle("Invert polarity", isOn: binding(\.invert))
                    Picker("Carrier", selection: binding(\.carrierOverride)) {
                        Text("Per code").tag(0)
                        Text("36 kHz").tag(36_000)
                        Text("38 kHz").tag(38_000)
                        Text("40 kHz").tag(40_000)
                    }
                    Stepper("Gap between codes: \(tx.settings.interCodeGapMs) ms",
                            value: binding(\.interCodeGapMs), in: 0...300, step: 10)
                } header: {
                    Text("Signal")
                } footer: {
                    Text("If nothing reacts at all, run the calibration: dongles differ in how their LED is wired to the audio channels.")
                }

                Section {
                    Toggle("Send without dongle", isOn: $tx.allowWithoutDongle)
                } footer: {
                    Text("For testing only: the IR tones then play from the speaker.")
                }

                if let db = app.database {
                    Section("Code database") {
                        LabeledContent("Remotes", value: "\(db.remotes.count)")
                        LabeledContent("Brands", value: "\(db.brands.count)")
                        Text("Sources: \(db.sources)").font(.footnote).foregroundStyle(.secondary)
                        if db.sources.contains("irdb") {
                            Text("Contains/accesses irdb by Simon Peter and contributors, used under permission. For licensing details and for information on how to contribute to the database, see https://github.com/probonopd/irdb")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                } else {
                    Section("Code database") {
                        Text("Missing from this build. Model lookup and auto-find are unavailable.")
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("Settings")
        }
    }

    private func binding<T>(_ keyPath: WritableKeyPath<WaveformSettings, T>) -> Binding<T> {
        Binding(get: { tx.settings[keyPath: keyPath] },
                set: { var s = tx.settings; s[keyPath: keyPath] = $0; tx.update(s) })
    }
}

/// Tries every waveform preset on a known code so you can see which one your dongle needs.
struct CalibrationView: View {
    @Environment(AppModel.self) private var app
    @Environment(IRTransmitter.self) private var tx
    @State private var codes: [Candidate] = []
    @State private var selected: Candidate?
    @State private var button: TestButton = .power

    var body: some View {
        Form {
            Section {
                Picker("Test button", selection: $button) {
                    Text("Power").tag(TestButton.power)
                    Text("Volume Up").tag(TestButton.volUp)
                }
                Picker("Your TV", selection: $selected) {
                    ForEach(codes) { c in Text(c.brandSummary).tag(Candidate?.some(c)) }
                }
            } header: {
                Text("1. Pick your TV's brand")
            } footer: {
                Text("These are the most common TV codes. If your brand is not listed, pick one with the same maker (e.g. Hisense also uses LG's code).")
            }

            Section {
                ForEach(WaveformSettings.Mode.allCases) { mode in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(mode.title)
                            if tx.settings.mode == mode {
                                Text("Current").font(.caption).foregroundStyle(.green)
                            }
                        }
                        Spacer()
                        Button("Send") { send(with: mode) }
                            .buttonStyle(.bordered)
                            .disabled(selected == nil)
                    }
                }
            } header: {
                Text("2. Try each waveform")
            } footer: {
                Text("Point the phone at the TV and tap Send on each row. The row you send last stays selected, so finish on the one that worked. If none work, try Square wave or Invert polarity in Settings and repeat.")
            }
        }
        .navigationTitle("Calibrate")
        .task(id: button) {
            guard let db = app.database else { return }
            codes = Array(db.candidates(buttons: button.dbButtons, categories: [.tv]).prefix(12))
            selected = codes.first
        }
    }

    private func send(with mode: WaveformSettings.Mode) {
        guard let selected, let signal = app.database?.signal(selected.id) else { return }
        var s = tx.settings
        s.mode = mode
        tx.update(s)
        Task { await tx.send(signal) }
    }
}
