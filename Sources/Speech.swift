import Speech

/// On-device speech recognition fed with the camera's own mic buffers (no second mic consumer).
final class Speech: ObservableObject {
    @Published var text = ""
    @Published var status = "starting…"

    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?   // guarded by lock (capture queue appends)
    private var task: SFSpeechRecognitionTask?
    private var running = false
    private var committed = ""
    /// Rare script words (ZONULIN, TLR4...) the recognizer should expect. Applied on the next restart.
    var hints: [String] = [] { didSet { lock.lock(); request?.endAudio(); lock.unlock() } }

    func start() {
        SFSpeechRecognizer.requestAuthorization { s in
            DispatchQueue.main.async {
                guard s == .authorized else { self.status = "Speech permission is off (Settings → Prompter)."; return }
                self.running = true
                self.begin()
            }
        }
    }

    // main thread
    private func begin() {
        guard running, let r = recognizer, r.isAvailable else { status = "Speech recognizer unavailable"; return }
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.addsPunctuation = false
        req.contextualStrings = Array(hints.prefix(100))
        if r.supportsOnDeviceRecognition { req.requiresOnDeviceRecognition = true }
        status = r.supportsOnDeviceRecognition ? "listening (on-device)" : "listening (server, may cut out)"
        lock.lock(); request = req; lock.unlock()
        let base = committed
        task = r.recognitionTask(with: req) { [weak self] res, err in
            DispatchQueue.main.async {
                guard let self else { return }
                if let res { self.text = base + res.bestTranscription.formattedString }
                guard err != nil || res?.isFinal == true else { return }
                self.lock.lock(); let current = self.request === req; if current { self.request = nil }; self.lock.unlock()
                guard current else { return }
                self.committed = self.text.isEmpty ? "" : self.text + " "
                // recognizer ends a task after silence or an error: start a fresh one
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.begin() }
            }
        }
    }

    /// Called on the capture queue for every mic buffer.
    func append(_ sb: CMSampleBuffer) {
        lock.lock(); let r = request; lock.unlock()
        r?.appendAudioSampleBuffer(sb)
    }
}
