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

    func start() {
        SFSpeechRecognizer.requestAuthorization { s in
            DispatchQueue.main.async {
                guard s == .authorized else { self.status = "Speech permission is off (Settings → Prompter)."; return }
                self.running = true
                self.begin()
                self.startWatchdog()
            }
        }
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
        lock.lock(); let r = request; lock.unlock()
        r?.appendAudioSampleBuffer(sb)
    }
}
