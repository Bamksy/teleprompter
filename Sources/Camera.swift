import AVFoundation
import VideoToolbox

struct CamFormat: Hashable {
    let index: Int       // into device.formats
    let short: Int       // 720 / 1080 / 2160
    let maxFPS: Double
    let hdr: Bool        // 10-bit, recorded as HLG HDR
}

/// Camera + mic. Records with AVAssetWriter so the same mic buffers also feed speech recognition.
final class Camera: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    let session = AVCaptureSession()
    @Published private(set) var formats: [CamFormat] = []
    @Published private(set) var stabOK = true   // false: this resolution/fps can't stabilize
    @Published private(set) var activeShort = 0
    @Published private(set) var activeFPS = 0.0
    @Published private(set) var isRecording = false
    @Published var lastTake: URL?
    @Published var error: String?
    /// bumps once the camera is set up and its on-screen view is upright (ends the flip animation)
    @Published private(set) var connected = 0

    var onAudio: ((CMSampleBuffer) -> Void)?
    /// the on-screen view; straightened every time the camera (re)connects, since that makes a new, sideways connection
    weak var previewView: CameraPreview.PreviewView?

    // everything below is touched only on `queue`
    private let queue = DispatchQueue(label: "capture")
    private var device: AVCaptureDevice?
    private var videoInput: AVCaptureDeviceInput?
    private let videoOut = AVCaptureVideoDataOutput()
    private let audioOut = AVCaptureAudioDataOutput()
    private var formatsQ: [CamFormat] = []
    private var fps = 30.0
    private var outShort: Int?   // scale the recording down to this short side (2K)
    private var wantTall = true   // portrait take: skip any frame still in the old orientation before the first one is written
    private var skipped = 0
    private var shapeChecked = false   // first frame after setup: does its shape match Vertical/Horizontal?
    private var writer: AVAssetWriter?
    private var vIn: AVAssetWriterInput?
    private var aIn: AVAssetWriterInput?
    private var recording = false
    private var started = false

    /// 1440 ("2K") isn't a camera format: it records the 4K format and scales down while encoding.
    func resolutions(hdr: Bool) -> [Int] {
        var r = Set(formats.filter { $0.hdr == hdr }.map(\.short))
        if r.contains(2160) { r.insert(1440) }
        return r.sorted()
    }
    func fpsOptions(short: Int, hdr: Bool) -> [Double] {
        let src = short == 1440 ? 2160 : short
        let m = formats.filter { $0.hdr == hdr && $0.short == src }.map(\.maxFPS).max() ?? 30
        return [24, 25, 30, 60, 120].filter { $0 <= m }
    }

    func start(_ p: Prefs) {
        Task {
            let cam = await AVCaptureDevice.requestAccess(for: .video)
            let mic = await AVCaptureDevice.requestAccess(for: .audio)
            guard cam && mic else { return report("Camera or microphone permission is off (Settings → Prompter).") }
            queue.async {
                self.session.beginConfiguration()
                self.session.automaticallyConfiguresCaptureDeviceForWideColor = false
                if let mic = AVCaptureDevice.default(for: .audio), let a = try? AVCaptureDeviceInput(device: mic), self.session.canAddInput(a) {
                    self.session.addInput(a)
                } else { self.report("Microphone not available.") }
                self.videoOut.alwaysDiscardsLateVideoFrames = false
                self.videoOut.setSampleBufferDelegate(self, queue: self.queue)
                self.audioOut.setSampleBufferDelegate(self, queue: self.queue)
                if self.session.canAddOutput(self.videoOut) { self.session.addOutput(self.videoOut) }
                if self.session.canAddOutput(self.audioOut) { self.session.addOutput(self.audioOut) }
                self.session.commitConfiguration()
                self.applyNow(p)
                self.session.startRunning()
                // Connecting the camera before it runs left it set up wrong until a front/back flip fixed it.
                // So do exactly what that flip does: reconnect the camera now that the session is running.
                self.device = nil
                self.applyNow(p)
            }
        }
    }

    /// Camera and mic off while the Takes screen covers them (they drained the battery during long sends).
    func pause() { queue.async { if !self.recording { self.session.stopRunning() } } }

    /// Back on, reconnecting the camera the same way start() does so it comes back upright.
    func resume(_ p: Prefs) {
        queue.async {
            guard !self.session.isRunning else { return }
            self.session.startRunning()
            self.device = nil
            self.applyNow(p)
        }
    }

    private func report(_ msg: String) { DispatchQueue.main.async { self.error = msg } }

    private static func formats(of dev: AVCaptureDevice) -> [CamFormat] {
        var seen = Set<CamFormat>()
        return dev.formats.enumerated().compactMap { i, f -> CamFormat? in
            let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            let sub = CMFormatDescriptionGetMediaSubType(f.formatDescription)
            let hdr = sub == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            guard hdr || sub == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                  abs(Double(d.width) / Double(d.height) - 16.0 / 9.0) < 0.01 else { return nil }   // 16:9 only
            let c = CamFormat(index: i, short: Int(min(d.width, d.height)),
                              maxFPS: f.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 30, hdr: hdr)
            let key = CamFormat(index: 0, short: c.short, maxFPS: c.maxFPS, hdr: c.hdr)
            return seen.insert(key).inserted ? c : nil
        }
    }

    func apply(_ p: Prefs) { queue.async { self.applyNow(p) } }

    private func applyNow(_ p: Prefs) {
        guard !recording else { return }
        let position: AVCaptureDevice.Position = p.backCamera ? .back : .front
        if device?.position != position {
            guard let dev = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position),
                  let input = try? AVCaptureDeviceInput(device: dev) else { return report("That camera is not available.") }
            session.beginConfiguration()
            if let old = videoInput { session.removeInput(old) }
            guard session.canAddInput(input) else { session.commitConfiguration(); return report("Could not switch camera.") }
            session.addInput(input)
            session.commitConfiguration()
            videoInput = input
            device = dev
            formatsQ = Camera.formats(of: dev)
            let list = formatsQ
            DispatchQueue.main.async { self.formats = list }
        }
        guard let dev = device else { return }
        let same = formatsQ.filter { $0.hdr == p.hdr }
        let want = p.resolution == 1440 ? 2160 : p.resolution
        // lowest max-fps format that still does the wanted fps = best quality (high-fps formats are often binned)
        guard let pick = same.filter({ $0.short == want && $0.maxFPS >= p.fps }).min(by: { $0.maxFPS < $1.maxFPS })
                ?? same.filter({ $0.short == want }).max(by: { $0.maxFPS < $1.maxFPS })
                ?? same.max(by: { $0.short < $1.short }) ?? formatsQ.first else { return report("No usable camera format.") }
        let rate = min(p.fps, pick.maxFPS)
        do {
            try dev.lockForConfiguration()
            let f = dev.formats[pick.index]
            if dev.activeFormat != f { dev.activeFormat = f }
            let t = CMTime(value: 1, timescale: CMTimeScale(rate))
            if dev.activeVideoMinFrameDuration != t {
                dev.activeVideoMinFrameDuration = t
                dev.activeVideoMaxFrameDuration = t
            }
            let space: AVCaptureColorSpace = pick.hdr && f.supportedColorSpaces.contains(.HLG_BT2020) ? .HLG_BT2020 : .sRGB
            if dev.activeColorSpace != space { dev.activeColorSpace = space }
            // keep refocusing on the face, gently (no visible focus "hunting")
            if dev.isFocusModeSupported(.continuousAutoFocus) { dev.focusMode = .continuousAutoFocus }
            if dev.isSmoothAutoFocusSupported { dev.isSmoothAutoFocusEnabled = true }
            dev.setExposureTargetBias(Float(p.exposure).clamped(dev.minExposureTargetBias, dev.maxExposureTargetBias))
            if p.autoWB {
                if dev.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) { dev.whiteBalanceMode = .continuousAutoWhiteBalance }
            } else if dev.isLockingWhiteBalanceWithCustomDeviceGainsSupported {
                // telling the camera the light is bluer (higher K) makes the picture warmer
                var g = dev.deviceWhiteBalanceGains(for: .init(temperature: Float(p.warmth), tint: 0))
                let m = dev.maxWhiteBalanceGain
                g.redGain = g.redGain.clamped(1, m); g.greenGain = g.greenGain.clamped(1, m); g.blueGain = g.blueGain.clamped(1, m)
                dev.setWhiteBalanceModeLocked(with: g, completionHandler: nil)
            }
            dev.unlockForConfiguration()
        } catch { return report("Could not set camera: \(error.localizedDescription)") }
        fps = rate
        wantTall = p.vertical
        shapeChecked = false
        outShort = p.resolution == 1440 && pick.short == 2160 ? 1440 : nil
        let shown = outShort ?? pick.short
        let pixel = pick.hdr ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        if (videoOut.videoSettings?[kCVPixelBufferPixelFormatTypeKey as String] as? OSType) != pixel {
            videoOut.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: pixel]
        }
        if let c = videoOut.connection(with: .video) {
            // turned upright here, when the camera is set up, not when recording starts: a turn made mid-stream
            // takes a moment, and the first frames of the take came out sideways
            let angle: CGFloat = p.vertical ? 90 : 0
            if c.isVideoRotationAngleSupported(angle) { c.videoRotationAngle = angle }
            if c.isVideoMirroringSupported { c.automaticallyAdjustsVideoMirroring = false; c.isVideoMirrored = p.mirror }
            // strongest stabilization this format allows (cinematic extended is what the Camera app uses for walking shots)
            let f = dev.activeFormat
            let mode = [AVCaptureVideoStabilizationMode.cinematicExtended, .cinematic, .standard].first { f.isVideoStabilizationModeSupported($0) }
            c.preferredVideoStabilizationMode = p.stabilize ? (mode ?? .off) : .off
            let ok = mode != nil
            DispatchQueue.main.async { self.stabOK = ok }
        }
        let dev_ = device
        DispatchQueue.main.async {
            self.activeShort = shown; self.activeFPS = rate; self.error = nil
            if let d = dev_ { self.previewView?.attach(d) }
            self.connected += 1
        }
    }

    /// Tap-to-focus/expose. `point` is in device coordinates (0...1).
    func focus(_ point: CGPoint) {
        queue.async {
            guard let d = self.device, (try? d.lockForConfiguration()) != nil else { return }
            // the front camera meters on the face by default and ignores the tapped point
            d.automaticallyAdjustsFaceDrivenAutoExposureEnabled = false
            d.isFaceDrivenAutoExposureEnabled = false
            d.automaticallyAdjustsFaceDrivenAutoFocusEnabled = false
            d.isFaceDrivenAutoFocusEnabled = false
            if d.isFocusPointOfInterestSupported && d.isFocusModeSupported(.continuousAutoFocus) {
                d.focusPointOfInterest = point; d.focusMode = .continuousAutoFocus
            }
            if d.isExposurePointOfInterestSupported && d.isExposureModeSupported(.continuousAutoExposure) {
                d.exposurePointOfInterest = point; d.exposureMode = .continuousAutoExposure
            }
            d.unlockForConfiguration()
        }
    }

    /// Mic loudness in dB (about -60 quiet … 0 loud), for the level bar.
    func micLevel() -> Float { audioOut.connection(with: .audio)?.audioChannels.first?.averagePowerLevel ?? -160 }

    /// Frames are already turned the way the Vertical/Horizontal setting says (see applyNow),
    /// so the mirror can only ever flip left-right.
    func startRecording(name: String) {
        queue.async {
            guard !self.recording else { return }
            self.skipped = 0
            let dir = FileManager.default.temporaryDirectory
            let stamp = Int(Date().timeIntervalSince1970)
            let url = dir.appendingPathComponent("\(name)_\(stamp).mov")
            do { self.writer = try AVAssetWriter(outputURL: url, fileType: .mov) }
            catch { return self.report("Could not start recording: \(error.localizedDescription)") }
            self.started = false
            self.recording = true
            DispatchQueue.main.async { self.isRecording = true; self.lastTake = nil }
        }
    }

    func stopRecording() {
        queue.async {
            guard self.recording else { return }
            self.recording = false
            guard let w = self.writer, self.started else {
                self.writer = nil
                DispatchQueue.main.async { self.isRecording = false; self.error = "Nothing was recorded. Try again." }
                return
            }
            self.vIn?.markAsFinished()
            self.aIn?.markAsFinished()
            self.writer = nil; self.vIn = nil; self.aIn = nil
            w.finishWriting {
                DispatchQueue.main.async {
                    self.isRecording = false
                    if w.status == .completed { self.lastTake = w.outputURL }
                    else { self.error = "Recording failed: \(w.error?.localizedDescription ?? "unknown")" }
                }
            }
        }
    }

    private func makeInputs(_ w: AVAssetWriter, width srcW: Int, height srcH: Int, hdr: Bool) {
        var width = srcW, height = srcH
        if let o = outShort, min(srcW, srcH) > o {
            let k = Double(o) / Double(min(srcW, srcH))
            width = Int((Double(srcW) * k / 2).rounded()) * 2
            height = Int((Double(srcH) * k / 2).rounded()) * 2
        }
        let bitrate = Int(videoBitrate(pixels: Double(width * height), fps: fps))
        var compression: [String: Any] = [AVVideoAverageBitRateKey: bitrate,
                                          AVVideoExpectedSourceFrameRateKey: Int(fps)]
        var settings: [String: Any] = [AVVideoCodecKey: AVVideoCodecType.hevc,
                                       AVVideoWidthKey: width, AVVideoHeightKey: height]
        if hdr {
            compression[AVVideoProfileLevelKey] = kVTProfileLevel_HEVC_Main10_AutoLevel as String
            settings[AVVideoColorPropertiesKey] = [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
                                                   AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_2100_HLG,
                                                   AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020]
        }
        settings[AVVideoCompressionPropertiesKey] = compression
        if width != srcW { settings[AVVideoScalingModeKey] = AVVideoScalingModeResizeAspectFill }
        let v = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        v.expectsMediaDataInRealTime = true
        let a = AVAssetWriterInput(mediaType: .audio,
                                   outputSettings: audioOut.recommendedAudioSettingsForAssetWriter(writingTo: .mov))
        a.expectsMediaDataInRealTime = true
        if w.canAdd(v) { w.add(v) }
        if w.canAdd(a) { w.add(a) }
        vIn = v; aIn = a
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sb: CMSampleBuffer, from connection: AVCaptureConnection) {
        if output === audioOut { onAudio?(sb) }
        // Front and back cameras sit at different angles in the phone, so the same turn gives tall frames on one
        // and wide on the other. Check the first frame after setup and turn the other way if the shape is wrong.
        if output === videoOut, !shapeChecked, let pb = CMSampleBufferGetImageBuffer(sb) {
            shapeChecked = true
            if (CVPixelBufferGetHeight(pb) > CVPixelBufferGetWidth(pb)) != wantTall {
                let other: CGFloat = connection.videoRotationAngle == 90 ? 0 : 90
                if connection.isVideoRotationAngleSupported(other) { connection.videoRotationAngle = other }
            }
        }
        guard recording, let w = writer else { return }
        if output === videoOut {
            if !started {
                guard let pb = CMSampleBufferGetImageBuffer(sb) else { return }
                // wait a few frames for the turn to apply, but never long enough to lose the take
                if (CVPixelBufferGetHeight(pb) > CVPixelBufferGetWidth(pb)) != wantTall && skipped < 60 { skipped += 1; return }
                makeInputs(w, width: CVPixelBufferGetWidth(pb), height: CVPixelBufferGetHeight(pb),
                           hdr: CVPixelBufferGetPixelFormatType(pb) == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)
                guard w.startWriting() else {
                    recording = false; writer = nil
                    DispatchQueue.main.async { self.isRecording = false }
                    return report("Writer failed: \(w.error?.localizedDescription ?? "unknown")")
                }
                w.startSession(atSourceTime: CMSampleBufferGetPresentationTimeStamp(sb))
                started = true
            }
            if let v = vIn, v.isReadyForMoreMediaData { v.append(sb) }
        } else if started, let a = aIn, a.isReadyForMoreMediaData {
            a.append(sb)
        }
    }
}

extension Comparable {
    func clamped(_ lo: Self, _ hi: Self) -> Self { min(max(self, lo), hi) }
}

/// Target video bitrate in bits per second. The recorder and the space-left estimate both use this.
/// 1080p up to 60 fps is a flat 20 Mbps; everything else is a capped bits-per-pixel rate.
func videoBitrate(pixels: Double, fps: Double) -> Double {
    if pixels <= 1920 * 1080 && fps <= 60 { return 20e6 }
    return min(160e6, max(25e6, pixels * fps * 0.25))
}
