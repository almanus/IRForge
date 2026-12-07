import MediaPlayer
import SwiftUI
import VisionKit

/// The system volume slider (apps cannot set the volume themselves).
struct SystemVolumeSlider: UIViewRepresentable {
    func makeUIView(context: Context) -> MPVolumeView { MPVolumeView(frame: .zero) }
    func updateUIView(_ view: MPVolumeView, context: Context) {}
}

/// Draws a signal's marks as bars, with its numbers underneath.
struct SignalDetailView: View {
    let title: String
    let signal: IRSignal
    var code: IRCodeRef? = nil
    @Environment(IRTransmitter.self) private var tx
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            Section {
                SignalTimeline(timings: signal.frame)
                    .frame(height: 64)
                    .listRowInsets(EdgeInsets(top: 14, leading: 14, bottom: 14, trailing: 14))
            }
            Section("Details") {
                if let code {
                    LabeledContent("Protocol", value: code.protocolName)
                    LabeledContent("Address", value: code.addressHex)
                    LabeledContent("Command", value: code.commandHex)
                }
                LabeledContent("Carrier", value: String(format: "%.1f kHz", Double(signal.carrier) / 1000))
                LabeledContent("Frame length", value: String(format: "%.1f ms", Double(signal.frame.reduce(0, +)) / 1000))
                LabeledContent("Sent per press", value: "\(signal.repeats)×")
                LabeledContent("Pulses", value: "\(signal.frame.count / 2)")
            }
            Section("Timings (µs)") {
                Text(signal.frame.map(String.init).joined(separator: " "))
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
            }
            Section {
                Button("Send", systemImage: "dot.radiowaves.right") { Task { await tx.send(signal) } }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("Done") { dismiss() } }
    }
}

struct SignalTimeline: View {
    let timings: [Int]

    var body: some View {
        Canvas { ctx, size in
            // Leave the trailing gap out so the pulses fill the width.
            let body = Array(timings.dropLast())
            let total = max(1, body.reduce(0, +))
            var x = 0.0
            for (i, t) in body.enumerated() {
                let w = Double(t) / Double(total) * size.width
                if i % 2 == 0 {
                    ctx.fill(Path(CGRect(x: x, y: 4, width: max(w, 0.6), height: size.height - 8)),
                             with: .color(.accentColor))
                }
                x += w
            }
            var base = Path()
            base.move(to: CGPoint(x: 0, y: size.height - 4))
            base.addLine(to: CGPoint(x: size.width, y: size.height - 4))
            ctx.stroke(base, with: .color(.secondary), lineWidth: 1)
        }
    }
}

/// Live camera text recognition: tap the model number on a label to use it.
struct TextScannerView: UIViewControllerRepresentable {
    let onText: (String) -> Void

    @MainActor static var isAvailable: Bool {
        DataScannerViewController.isSupported && DataScannerViewController.isAvailable
    }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let vc = DataScannerViewController(recognizedDataTypes: [.text()], qualityLevel: .accurate,
                                           isHighlightingEnabled: true)
        vc.delegate = context.coordinator
        try? vc.startScanning()
        return vc
    }

    func updateUIViewController(_ vc: DataScannerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onText: onText) }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let onText: (String) -> Void
        init(onText: @escaping (String) -> Void) { self.onText = onText }

        func dataScanner(_ dataScanner: DataScannerViewController, didTapOn item: RecognizedItem) {
            if case .text(let text) = item {
                onText(text.transcript)
            }
        }
    }
}

struct ScannerSheet: View {
    let onText: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            TextScannerView { text in
                onText(text)
                dismiss()
            }
            .ignoresSafeArea()
            .navigationTitle("Tap the model number")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Cancel") { dismiss() } }
        }
    }
}

/// Searchable brand list for the auto-find scope.
struct BrandPicker: View {
    let brands: [Brand]
    @Binding var selection: Brand?
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    var body: some View {
        List {
            Button("Any brand") { selection = nil; dismiss() }
            ForEach(filtered) { b in
                Button {
                    selection = b
                    dismiss()
                } label: {
                    HStack {
                        Text(b.name).foregroundStyle(.primary)
                        Spacer()
                        if selection == b { Image(systemName: "checkmark") }
                    }
                }
            }
        }
        .searchable(text: $query)
        .navigationTitle("Brand")
    }

    private var filtered: [Brand] {
        query.isEmpty ? brands : brands.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }
}
