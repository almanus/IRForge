import AVFoundation
import Observation

/// Sends IR codes by playing synthesized audio into the USB-C audio IR dongle.
///
/// The engine stays running (playing silence) while the app is active so the dongle never
/// has to wake up mid-code, and sequences are scheduled a few codes ahead for gapless playback.
@MainActor
@Observable
final class IRTransmitter {
    private(set) var settings = WaveformSettings.load()
    private(set) var dongleConnected = false
    private(set) var outputName = "None"
    private(set) var volume: Float = 1
    private(set) var sampleRate: Double = 48_000
    private(set) var lastError: String?
    private(set) var isSending = false
    /// Increments every time a code goes out (drives the "LED" flash in the UI).
    private(set) var pulse = 0
    /// Lets you test without the dongle (the tones then come out of the speaker).
    var allowWithoutDongle = false

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    @ObservationIgnored private var format: AVAudioFormat?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var run: SequenceRun?
    @ObservationIgnored private var holdTask: Task<Void, Never>?
    @ObservationIgnored private var repeating = false
    @ObservationIgnored private var configuring = false
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var volumeObservation: NSKeyValueObservation?

    init() {
        engine.attach(player)
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil,
                                        queue: .main) { [weak self] _ in
            Task { @MainActor in self?.routeChanged() }
        })
        observers.append(nc.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine,
                                        queue: .main) { [weak self] _ in
            Task { @MainActor in self?.configure() }
        })
        observers.append(nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil,
                                        queue: .main) { [weak self] note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            guard raw == AVAudioSession.InterruptionType.ended.rawValue else { return }
            Task { @MainActor in self?.configure() }
        })
        volumeObservation = AVAudioSession.sharedInstance().observe(\.outputVolume, options: [.initial, .new]) {
            [weak self] session, _ in
            let v = session.outputVolume
            Task { @MainActor in self?.volume = v }
        }
        configure()
    }

    // MARK: Setup

    func update(_ newSettings: WaveformSettings) {
        let modeChanged = newSettings.mode != settings.mode
        settings = newSettings
        newSettings.save()
        if modeChanged { configure() }
    }

    func configure() {
        guard !configuring else { return }
        configuring = true
        defer { configuring = false }

        let session = AVAudioSession.sharedInstance()
        do {
            // .playback without mixWithOthers: other audio would corrupt the IR waveform.
            try session.setCategory(.playback, mode: .default, options: [])
            try session.setPreferredSampleRate(settings.mode == .fullCarrier ? 96_000 : 48_000)
            try session.setActive(true)
        } catch {
            lastError = "Audio session: \(error.localizedDescription)"
        }

        cancelPlayback()
        engine.stop()
        let hardware = engine.outputNode.outputFormat(forBus: 0)
        let rate = hardware.sampleRate > 0 ? hardware.sampleRate : session.sampleRate
        guard let fmt = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2) else { return }
        format = fmt
        sampleRate = rate
        engine.disconnectNodeOutput(player)
        engine.connect(player, to: engine.mainMixerNode, format: fmt)
        engine.mainMixerNode.outputVolume = 1
        do {
            try engine.start()
            player.play()
            lastError = nil
        } catch {
            lastError = "Audio engine: \(error.localizedDescription)"
        }
        refreshRoute()
    }

    private func routeChanged() {
        refreshRoute()
        if !engine.isRunning { configure() }
    }

    private func refreshRoute() {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        let wired: Set<AVAudioSession.Port> = [.usbAudio, .headphones, .lineOut]
        let dongle = outputs.first { wired.contains($0.portType) }
        dongleConnected = dongle != nil
        outputName = (dongle ?? outputs.first)?.portName ?? "None"
    }

    private var canSend: Bool {
        if dongleConnected || allowWithoutDongle { return true }
        lastError = "Plug in the IR dongle first."
        return false
    }

    private func ensureRunning() {
        if !engine.isRunning { configure() }
    }

    // MARK: Sending

    /// Stops whatever is playing. Pending `playSequence` calls return false.
    func cancelPlayback() {
        generation += 1
        holdTask?.cancel()
        holdTask = nil
        repeating = false
        player.stop()
        if engine.isRunning { player.play() }
        if let run {
            self.run = nil
            run.finish(false)
        }
        isSending = false
    }

    /// Sends one press and waits until it has been played.
    @discardableResult
    func send(_ signal: IRSignal) async -> Bool {
        await playSequence([signal])
    }

    /// Plays signals back to back. `onFinished(i)` is called once signal `i` has been played.
    /// Returns false when cancelled.
    @discardableResult
    func playSequence(_ signals: [IRSignal], extraGapUs: Int? = nil,
                      onFinished: @escaping (Int) -> Void = { _ in }) async -> Bool {
        await playSequence(count: signals.count, extraGapUs: extraGapUs, signal: { signals[$0] },
                           onFinished: onFinished)
    }

    /// Same, but signals are produced on demand, so sweeps of tens of thousands of codes stay cheap.
    @discardableResult
    func playSequence(count: Int, extraGapUs: Int? = nil, signal: @escaping (Int) -> IRSignal?,
                      onFinished: @escaping (Int) -> Void = { _ in }) async -> Bool {
        cancelPlayback()
        guard canSend else { return false }
        ensureRunning()
        guard count > 0 else { return true }
        let gap = extraGapUs ?? (count > 1 ? settings.interCodeGapMs * 1000 : 0)
        let run = SequenceRun(count: count, provider: signal, gapUs: gap, generation: generation,
                              onFinished: onFinished)
        self.run = run
        isSending = true
        return await withCheckedContinuation { continuation in
            run.continuation = continuation
            scheduleAhead(run)
        }
    }

    /// Touch-down on a remote button: send immediately, start repeating if it is held.
    func pressBegan(_ signal: IRSignal) {
        cancelPlayback()
        guard canSend else { return }
        ensureRunning()
        guard let press = makeBuffer(signal.pressTimings, carrier: signal.carrier) else { return }
        player.scheduleBuffer(press, completionHandler: nil)
        pulse += 1
        let gen = generation
        holdTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            guard let self, !Task.isCancelled, self.generation == gen else { return }
            var loop = signal.frame
            // Keep repeated presses at least 150 ms apart so TVs register each one.
            let period = loop.reduce(0, +)
            if period < 150_000 { loop[loop.count - 1] += 150_000 - period }
            guard let buffer = self.makeBuffer(loop, carrier: signal.carrier) else { return }
            self.player.scheduleBuffer(buffer, at: nil, options: .loops, completionHandler: nil)
            self.repeating = true
        }
    }

    func pressEnded() {
        holdTask?.cancel()
        holdTask = nil
        guard repeating, let format, let silence = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 64),
              let channels = silence.floatChannelData else { return }
        silence.frameLength = 64
        for c in 0..<Int(format.channelCount) { channels[c].update(repeating: 0, count: 64) }
        // Lets the current repetition finish instead of cutting a code in half.
        player.scheduleBuffer(silence, at: nil, options: .interruptsAtLoop, completionHandler: nil)
        repeating = false
    }

    private func scheduleAhead(_ run: SequenceRun) {
        while run.next < run.count && run.next - run.finished < 4 {
            let index = run.next
            run.next += 1
            guard let signal = run.provider(index), !signal.frame.isEmpty else {
                run.finished += 1
                run.onFinished(index)
                continue
            }
            var timings = signal.pressTimings
            timings[timings.count - 1] += run.gapUs
            guard let buffer = makeBuffer(timings, carrier: signal.carrier) else {
                run.finished += 1
                run.onFinished(index)
                continue
            }
            let gen = run.generation
            player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.generation == gen, let current = self.run, current === run else { return }
                    self.completed(index, in: run)
                }
            }
        }
        if run.finished >= run.count { done(run) }
    }

    private func completed(_ index: Int, in run: SequenceRun) {
        run.finished += 1
        pulse += 1
        run.onFinished(index)
        if run.finished >= run.count {
            done(run)
        } else {
            scheduleAhead(run)
        }
    }

    private func done(_ run: SequenceRun) {
        guard self.run === run else { return }
        self.run = nil
        isSending = false
        run.finish(true)
    }

    private func makeBuffer(_ timings: [Int], carrier: Int) -> AVAudioPCMBuffer? {
        guard let format, !timings.isEmpty else { return nil }
        let samples = WaveformSynth.render(timings: timings, carrier: carrier,
                                           sampleRate: format.sampleRate, settings: settings)
        let n = samples.left.count
        guard n > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n)),
              let channels = buffer.floatChannelData else { return nil }
        buffer.frameLength = AVAudioFrameCount(n)
        samples.left.withUnsafeBufferPointer { channels[0].update(from: $0.baseAddress!, count: n) }
        samples.right.withUnsafeBufferPointer { channels[1].update(from: $0.baseAddress!, count: n) }
        return buffer
    }
}

@MainActor
private final class SequenceRun {
    let count: Int
    let provider: (Int) -> IRSignal?
    let gapUs: Int
    let generation: Int
    let onFinished: (Int) -> Void
    var next = 0
    var finished = 0
    var continuation: CheckedContinuation<Bool, Never>?

    init(count: Int, provider: @escaping (Int) -> IRSignal?, gapUs: Int, generation: Int,
         onFinished: @escaping (Int) -> Void) {
        self.count = count
        self.provider = provider
        self.gapUs = gapUs
        self.generation = generation
        self.onFinished = onFinished
    }

    func finish(_ ok: Bool) {
        continuation?.resume(returning: ok)
        continuation = nil
    }
}
