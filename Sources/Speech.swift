import AVFoundation
import Speech

/// On-device speech recognition fed with the camera's own mic buffers (no second mic consumer).
/// Apple's on-device recognizer can go quiet mid-take with no error and no final result.
/// A watchdog restarts it whenever no result has come in for a moment, it retries when the
/// recognizer is briefly unavailable, and late results from an old task are ignored.
final class Speech: ObservableObject {
    @Published var text = ""
    @Published var status = "starting…"

    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?   // guarded by lock (capture queue appends)
    private var task: SFSpeechRecognitionTask?                     // main thread
    private var running = false
    private var committed = ""
    private var gen = 0                   // main thread: id of the current task; older callbacks are dropped
    private var lastHeard = Date()        // main thread: last result from the current task
    private var watchdog: Timer?
    private let stallLimit: TimeInterval = 2.5

    /// Rare script words (ZONULIN, TLR4...) the recognizer should expect. Applied by restarting.
    var hints: [String] = [] { didSet { DispatchQueue.main.async { self.restart() } } }

    private var modern: AnyObject?   // iOS 26+: Apple's newer recognizer (Live26) instead of the old one

    func start() {
        SFSpeechRecognizer.requestAuthorization { s in
            DispatchQueue.main.async {
                guard s == .authorized else { self.status = "Speech permission is off (Settings → Prompter)."; return }
                if #available(iOS 26, *) {
                    self.startLive()
                } else {
                    self.startOld()
                }
            }
        }
    }

    /// Main thread. The recognizer can end on its own (app in the background, a phone call): start a new one
    /// after the words so far. If it ends right away or can't start, use the old recognizer.
    @available(iOS 26, *)
    private func startLive() {
        status = "getting Apple's speech model…"
        let base = text.isEmpty ? "" : text + " ", began = Date()
        Task { @MainActor in
            let live = await Live26.make(onText: { [weak self] t in self?.text = base + t }, onEnd: { [weak self] in
                guard let self else { return }
                if Date().timeIntervalSince(began) < 5 { self.startOld() } else { self.startLive() }
            })
            guard let live else { self.startOld(); return }
            self.lock.lock(); self.modern = live; self.lock.unlock()
            self.status = "listening (iOS 26 recognizer)"
        }
    }

    // main thread
    private func startOld() {
        lock.lock(); modern = nil; lock.unlock()
        committed = text.isEmpty ? "" : text + " "
        running = true
        begin()
        startWatchdog()
    }

    // main thread
    private func startWatchdog() {
        watchdog?.invalidate()
        watchdog = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self, self.running else { return }
            if self.task == nil || Date().timeIntervalSince(self.lastHeard) > self.stallLimit { self.restart() }
        }
    }

    // main thread: keep what was heard, drop the old task, start a fresh one right away
    private func restart() {
        guard running else { return }
        gen += 1
        lock.lock(); let old = request; request = nil; lock.unlock()
        old?.endAudio()
        task?.cancel(); task = nil
        let t = text.trimmingCharacters(in: .whitespaces)
        committed = t.isEmpty ? "" : t + " "
        begin()
    }

    // main thread
    private func begin() {
        guard running else { return }
        lastHeard = Date()
        guard let r = recognizer, r.isAvailable else { status = "speech unavailable, retrying…"; return }
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.addsPunctuation = false
        req.contextualStrings = Array(hints.prefix(100))
        if r.supportsOnDeviceRecognition { req.requiresOnDeviceRecognition = true }
        status = r.supportsOnDeviceRecognition ? "listening (on-device)" : "listening (server, may cut out)"
        gen += 1
        let myGen = gen
        let base = committed
        lock.lock(); request = req; lock.unlock()
        task = r.recognitionTask(with: req) { [weak self] res, err in
            DispatchQueue.main.async {
                guard let self, myGen == self.gen else { return }   // result from an old task
                if let res {
                    self.text = base + res.bestTranscription.formattedString
                    self.lastHeard = Date()
                }
                if err != nil || res?.isFinal == true { self.restart() }
            }
        }
    }

    /// Called on the capture queue for every mic buffer.
    func append(_ sb: CMSampleBuffer) {
        lock.lock(); let r = request; let m = modern; lock.unlock()
        if #available(iOS 26, *), let live = m as? Live26 { live.feed(sb); return }
        r?.appendAudioSampleBuffer(sb)
    }
}

/// Apple's iOS 26 recognizer (SpeechAnalyzer + SpeechTranscriber): built for long, continuous speech and
/// gives quick "volatile" guesses that firm up, which is what the voice follow needs.
/// shortcut: script hints (rare words) aren't passed to it, add AnalysisContext if it mishears them.
@available(iOS 26, *)
final class Live26 {
    private let input: AsyncStream<AnalyzerInput>.Continuation
    private let outFormat: AVAudioFormat
    private var converter: AVAudioConverter?   // capture queue only
    private let analyzer: SpeechAnalyzer

    private init(input: AsyncStream<AnalyzerInput>.Continuation, format: AVAudioFormat, analyzer: SpeechAnalyzer) {
        self.input = input; outFormat = format; self.analyzer = analyzer
    }

    @MainActor static func make(onText: @escaping (String) -> Void, onEnd: @escaping () -> Void) async -> Live26? {
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-US")) else { return nil }
        // fastResults: words come out as he says them; without it Apple holds them back to polish the text first
        let tr = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
        do {
            if let req = try await AssetInventory.assetInstallationRequest(supporting: [tr]) { try await req.downloadAndInstall() }
        } catch { return nil }
        guard let fmt = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [tr]) else { return nil }
        let (stream, cont) = AsyncStream.makeStream(of: AnalyzerInput.self)
        let analyzer = SpeechAnalyzer(modules: [tr])
        do { try await analyzer.start(inputSequence: stream) } catch { return nil }
        let live = Live26(input: cont, format: fmt, analyzer: analyzer)
        Task {
            var done = ""   // finalized text so far; the volatile guess goes after it
            do {
                for try await r in tr.results {
                    let t = String(r.text.characters).trimmingCharacters(in: .whitespaces)
                    if r.isFinal { done += t + " " }
                    let shown = r.isFinal ? done : done + t
                    await MainActor.run { onText(shown) }
                }
            } catch {}
            await MainActor.run { onEnd() }
        }
        return live
    }

    /// Camera mic buffer -> the format the model wants. Called on the capture queue.
    func feed(_ sb: CMSampleBuffer) {
        guard let fd = CMSampleBufferGetFormatDescription(sb),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(fd),
              let inFmt = AVAudioFormat(streamDescription: asbd) else { return }
        let n = AVAudioFrameCount(CMSampleBufferGetNumSamples(sb))
        guard n > 0, let inBuf = AVAudioPCMBuffer(pcmFormat: inFmt, frameCapacity: n) else { return }
        inBuf.frameLength = n
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sb, at: 0, frameCount: Int32(n), into: inBuf.mutableAudioBufferList) == noErr else { return }
        if converter?.inputFormat != inFmt { converter = AVAudioConverter(from: inFmt, to: outFormat) }
        guard let conv = converter else { return }
        let cap = AVAudioFrameCount(Double(n) * outFormat.sampleRate / inFmt.sampleRate) + 16
        guard let out = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: cap) else { return }
        var given = false
        var err: NSError?
        conv.convert(to: out, error: &err) { _, status in
            if given { status.pointee = .noDataNow; return nil }
            given = true; status.pointee = .haveData; return inBuf
        }
        if err == nil, out.frameLength > 0 { input.yield(AnalyzerInput(buffer: out)) }
    }
}
