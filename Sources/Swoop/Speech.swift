import AppKit
import AVFoundation
import AudioToolbox
import CoreAudio
import Speech
import SwoopCore

/// Which microphone Swoop listens on. Opening a Bluetooth headset's mic (AirPods) switches it into call
/// mode, and music in it turns muffled and mono. So when the default input is Bluetooth, Swoop listens on
/// the Mac's own microphone instead and the headset stays in music mode.
enum Mic {
    private static func address(_ sel: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func defaultInput() -> AudioDeviceID? {
        var a = address(kAudioHardwarePropertyDefaultInputDevice)
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &id) == noErr, id != 0 else { return nil }
        return id
    }

    static func transport(_ id: AudioDeviceID) -> UInt32 {
        var a = address(kAudioDevicePropertyTransportType)
        var t: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        _ = AudioObjectGetPropertyData(id, &a, 0, nil, &size, &t)
        return t
    }

    static func isBluetooth(_ id: AudioDeviceID) -> Bool {
        let t = transport(id)
        return t == kAudioDeviceTransportTypeBluetooth || t == kAudioDeviceTransportTypeBluetoothLE
    }

    static func hasInput(_ id: AudioDeviceID) -> Bool {
        var a = address(kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(id, &a, 0, nil, &size) == noErr && size > 0
    }

    static func devices() -> [AudioDeviceID] {
        var a = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        let sys = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(sys, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(sys, &a, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    static func name(_ id: AudioDeviceID) -> String {
        var a = address(kAudioObjectPropertyName)
        var n: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, &n) == noErr, let n else { return "microphone" }
        return n.takeRetainedValue() as String
    }

    /// The mic to use instead of the default, or nil to keep the default (it is not Bluetooth, or there is no other).
    static func replacement() -> AudioDeviceID? {
        guard let d = defaultInput(), isBluetooth(d) else { return nil }
        let others = devices().filter {
            let t = transport($0)
            return hasInput($0) && !isBluetooth($0) && t != kAudioDeviceTransportTypeVirtual && t != kAudioDeviceTransportTypeAggregate
        }
        return others.first { transport($0) == kAudioDeviceTransportTypeBuiltIn } ?? others.first
    }

    /// Sound goes to speakers the microphone can hear (the Mac's own, a display, AirPlay), not headphones.
    static func outputIsSpeaker() -> Bool {
        var a = address(kAudioHardwarePropertyDefaultOutputDevice)
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &id) == noErr, id != 0 else { return true }
        let t = transport(id)
        if t == kAudioDeviceTransportTypeBluetooth || t == kAudioDeviceTransportTypeBluetoothLE || t == kAudioDeviceTransportTypeUSB { return false }
        if t == kAudioDeviceTransportTypeBuiltIn {
            // The built-in output reports headphones ('hdpn') when something is plugged into the jack.
            var src = address(kAudioDevicePropertyDataSource, kAudioObjectPropertyScopeOutput)
            var code: UInt32 = 0
            var sz = UInt32(MemoryLayout<UInt32>.size)
            if AudioObjectGetPropertyData(id, &src, 0, nil, &sz, &code) == noErr, code == 0x6864_706E { return false }
        }
        return true
    }

    /// Which other apps are using audio right now, per app (Core Audio process objects, macOS 14.2+).
    /// output: playing sound (music, a video, a call); input: using a microphone (a call, a recording).
    /// Apps whose open sound channel does not mean sound is playing.
    static let silentHolders = ["Windows App", "Microsoft Remote Desktop", "Remote Desktop", "Parsec", "Jump Desktop", "Screens",
                                "VMware Fusion", "Parallels Desktop", "UTM", "Chrome Remote Desktop", "AnyDesk", "TeamViewer", "Citrix"]
    nonisolated(unsafe) static var lastPlayers: [String] = []

    static func otherApps() -> (output: Bool, input: Bool)? {
        guard #available(macOS 14.2, *) else { return nil }
        var a = address(kAudioHardwarePropertyProcessObjectList)
        var size: UInt32 = 0
        let sys = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(sys, &a, 0, nil, &size) == noErr, size > 0 else { return nil }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(sys, &a, 0, nil, &size, &ids) == noErr else { return nil }
        var out = false, inp = false
        var users: [String] = []
        lastPlayers = []
        let me = getpid()
        for id in ids {
            var pa = address(kAudioProcessPropertyPID)
            var pid: pid_t = 0
            var sz = UInt32(MemoryLayout<pid_t>.size)
            guard AudioObjectGetPropertyData(id, &pa, 0, nil, &sz, &pid) == noErr, pid != me else { continue }
            func flag(_ sel: AudioObjectPropertySelector) -> Bool {
                var fa = address(sel)
                var v: UInt32 = 0
                var fs = UInt32(MemoryLayout<UInt32>.size)
                return AudioObjectGetPropertyData(id, &fa, 0, nil, &fs, &v) == noErr && v != 0
            }
            // Remote desktops and virtual machines keep a sound channel open even when silent: that is not music.
            if flag(kAudioProcessPropertyIsRunningOutput) {
                let name = NSRunningApplication(processIdentifier: pid)?.localizedName ?? ""
                if !Mic.silentHolders.contains(where: { name.localizedCaseInsensitiveContains($0) }) { out = true; lastPlayers.append(name) }
            }
            // A call happens in an app (Teams, Zoom, FaceTime, a browser). macOS's own speech services (corespeechd for
            // Siri and Dictation) also open the microphone, and are not a call.
            if flag(kAudioProcessPropertyIsRunningInput), let app = NSRunningApplication(processIdentifier: pid),
               !(app.bundleURL?.path.hasPrefix("/System/Library/") ?? true) {
                inp = true
                users.append(app.localizedName ?? "pid \(pid)")
            }
        }
        lastMicUsers = users
        return (out, inp)
    }

    /// The apps that held a microphone at the last check (for the log: which "call" it was).
    nonisolated(unsafe) static var lastMicUsers: [String] = []

    /// Another app is using a microphone: most likely a call, where what you say is meant for people, not Swoop.
    static func otherAppUsesMic() -> Bool { otherApps()?.input ?? false }

    /// Something is playing right now (any output), for "pause" that only pauses and "play" that only plays.
    static func somethingPlaying() -> Bool {
        if let o = otherApps() { return o.output }
        var a = address(kAudioHardwarePropertyDefaultOutputDevice)
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &id) == noErr, id != 0 else { return false }
        var running = address(kAudioDevicePropertyDeviceIsRunningSomewhere)
        var v: UInt32 = 0
        var sz = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(id, &running, 0, nil, &sz, &v) == noErr && v != 0
    }

    /// Something is playing through the speakers right now (a video, music, a call): the microphone hears it.
    static func outputPlaying() -> Bool {
        guard outputIsSpeaker() else { return false }
        if let o = otherApps() { return o.output }
        guard outputIsSpeaker() else { return false }
        var a = address(kAudioHardwarePropertyDefaultOutputDevice)
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &id) == noErr, id != 0 else { return false }
        var running = address(kAudioDevicePropertyDeviceIsRunningSomewhere)
        var v: UInt32 = 0
        var sz = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(id, &running, 0, nil, &sz, &v) == noErr && v != 0
    }

    /// What Swoop would listen on right now, for the status line.
    static func describe() -> String {
        if let r = replacement(), let d = defaultInput() { return "\(name(r)) (keeps \(name(d)) in music mode)" }
        return defaultInput().map(name) ?? "none"
    }
}

/// Speech on this Mac, two ways:
/// - push to talk: the microphone is open only while the key is held, and on release the latest partial
///   is used at once when speech had already settled;
/// - hands-free: the microphone stays open and recognition runs in short segments that are renewed
///   after every command (and on their own), so a long session never hits the recognizer's limits.
final class Listener {
    private let engine = AVAudioEngine()
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var latest = ""
    private var lastPartialAt: UInt64 = 0
    private var finalText: String?
    private var waiting: ((String) -> Void)?
    private let lock = NSLock()
    private var tapInstalled = false
    private var lastLevel: UInt64 = 0
    private var configObserver: NSObjectProtocol?
    private(set) var micName = ""
    private var starting = false

    private(set) var continuous = false
    private var segment = 0
    private var context: [String] = []

    var onPartial: ((String) -> Void)?            // push to talk
    var onLevel: ((Double) -> Void)?
    var onContinuous: ((String) -> Void)?         // hands-free, on the main thread
    var onSegmentEnded: (() -> Void)?             // the recognizer closed a segment by itself
    private(set) var onDevice = false

    /// When on, the audio of the current phrase is kept (16 kHz mono 16-bit) for transcription by Groq.
    var captureAudio = false
    private var pcm = Data()
    private var converter: AVAudioConverter?
    private let pcmFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)!

    /// This phrase's audio so far (since listening started or the last segment began).
    func segmentAudio() -> Data { lock.withLock { pcm } }

    private func keep(_ buffer: AVAudioPCMBuffer) {
        if converter == nil || converter?.inputFormat != buffer.format { converter = AVAudioConverter(from: buffer.format, to: pcmFormat) }
        guard let converter else { return }
        let cap = AVAudioFrameCount(Double(buffer.frameLength) * 16000 / buffer.format.sampleRate + 64)
        guard let out = AVAudioPCMBuffer(pcmFormat: pcmFormat, frameCapacity: cap) else { return }
        var fed = false
        var err: NSError?
        converter.convert(to: out, error: &err) { _, status in
            if fed { status.pointee = .noDataNow; return nil }
            fed = true
            status.pointee = .haveData
            return buffer
        }
        guard err == nil, let p = out.int16ChannelData?[0], out.frameLength > 0 else { return }
        let chunk = Data(bytes: p, count: Int(out.frameLength) * 2)
        lock.withLock {
            pcm.append(chunk)
            let limit = 16000 * 2 * 30   // 30 s at most
            if pcm.count > limit { pcm.removeFirst(pcm.count - limit) }
        }
    }

    init() {
        for id in [Locale.current.identifier, "en-US"] {
            if let r = SFSpeechRecognizer(locale: Locale(identifier: id)), r.isAvailable {
                recognizer = r
                if r.supportsOnDeviceRecognition { break }
            }
        }
        onDevice = recognizer?.supportsOnDeviceRecognition ?? false
        // Headphones connected or removed while listening: the engine stops; pick the mic again and carry on.
        configObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            // Never from inside startEngine (choosing the device can post this), and never twice at once.
            DispatchQueue.main.async {
                guard let self, !self.starting, !self.engine.isRunning, self.continuous || self.request != nil else { return }
                self.stopEngine()
                try? self.startEngine()
            }
        }
    }

    static func requestPermissions(_ done: @escaping (Bool) -> Void) {
        SFSpeechRecognizer.requestAuthorization { status in
            AVCaptureDevice.requestAccess(for: .audio) { mic in
                done(status == .authorized && mic)
            }
        }
    }

    static var authorized: Bool {
        SFSpeechRecognizer.authorizationStatus() == .authorized && AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }

    private func makeRequest() -> SFSpeechAudioBufferRecognitionRequest {
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.requiresOnDeviceRecognition = recognizer?.supportsOnDeviceRecognition ?? false
        req.taskHint = .confirmation
        req.addsPunctuation = false
        req.contextualStrings = Array(context.prefix(100))
        return req
    }

    /// One tap for both modes: audio goes to whichever request is current.
    private func startEngine() throws {
        starting = true
        defer { starting = false }
        let input = engine.inputNode
        if !tapInstalled {
            // Choose the device before reading its format.
            let device = Mic.replacement() ?? Mic.defaultInput()
            if var d = device, let au = input.audioUnit {
                let st = AudioUnitSetProperty(au, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &d,
                                              UInt32(MemoryLayout<AudioDeviceID>.size))
                micName = st == noErr ? Mic.name(d) : "default microphone"
            }
            let format = input.outputFormat(forBus: 0)
            input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
                guard let self else { return }
                self.lock.lock(); let r = self.request; self.lock.unlock()
                r?.append(buffer)
                if self.captureAudio { self.keep(buffer) }
                let now = Timeline.now()
                guard Timeline.ms(self.lastLevel, now) > 33, let ch = buffer.floatChannelData?[0] else { return }
                self.lastLevel = now
                let n = Int(buffer.frameLength)
                var sum: Float = 0
                var i = 0
                while i < n { sum += ch[i] * ch[i]; i += 4 }
                let rms = sqrt(sum / Float(max(1, n / 4)))
                self.onLevel?(Double(min(1, rms * 14)))
            }
            tapInstalled = true
        }
        if !engine.isRunning {
            engine.prepare()
            try engine.start()
        }
    }

    private func stopEngine() {
        if engine.isRunning { engine.stop() }
        if tapInstalled { engine.inputNode.removeTap(onBus: 0); tapInstalled = false }
    }

    // MARK: Push to talk

    func start(context: [String]) throws {
        cancel()
        guard let recognizer else { throw NSError(domain: "Swoop", code: 1, userInfo: [NSLocalizedDescriptionKey: "Speech recognition is not available"]) }
        self.context = context
        let req = makeRequest()
        lock.lock(); latest = ""; finalText = nil; lastPartialAt = 0; request = req; pcm.removeAll(keepingCapacity: true); lock.unlock()
        try startEngine()
        task = recognizer.recognitionTask(with: req) { [weak self] result, error in
            guard let self else { return }
            if let result {
                let text = result.bestTranscription.formattedString
                self.lock.lock()
                self.latest = text
                self.lastPartialAt = Timeline.now()
                if result.isFinal { self.finalText = text }
                let w = result.isFinal ? self.waiting : nil
                if w != nil { self.waiting = nil }
                self.lock.unlock()
                self.onPartial?(text)
                w?(text)
            }
            if error != nil {
                self.lock.lock()
                let w = self.waiting; self.waiting = nil
                let t = self.latest
                self.lock.unlock()
                w?(t)
            }
        }
    }

    /// Stop listening and hand back the transcript as fast as it can be trusted.
    func stop(_ completion: @escaping (String) -> Void) {
        stopEngine()
        lock.lock()
        let req = request; request = nil
        let text = latest
        let settledMs = lastPartialAt == 0 ? 0 : Timeline.ms(lastPartialAt, Timeline.now())
        lock.unlock()
        req?.endAudio()
        if !text.isEmpty && settledMs > 160 {
            task?.finish()
            completion(text)
            return
        }
        lock.lock(); waiting = completion; lock.unlock()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let w = self.waiting; self.waiting = nil
            let t = self.finalText ?? self.latest
            self.lock.unlock()
            w?(t)
            self.task?.finish()
        }
    }

    func cancel() {
        continuous = false
        stopEngine()
        task?.cancel()
        task = nil
        lock.lock(); request = nil; waiting = nil; lock.unlock()
    }

    // MARK: Hands-free

    func startContinuous(context: [String]) throws {
        cancel()
        guard recognizer != nil else { throw NSError(domain: "Swoop", code: 1, userInfo: [NSLocalizedDescriptionKey: "Speech recognition is not available"]) }
        self.context = context
        continuous = true
        try startEngine()
        newSegment()
    }

    /// Close the current segment and start a fresh one; audio keeps flowing into the new one.
    func rollover(context: [String]? = nil) {
        guard continuous else { return }
        if let context { self.context = context }
        let old = task
        lock.lock(); let oldReq = request; lock.unlock()
        newSegment()
        oldReq?.endAudio()
        old?.cancel()
    }

    private func newSegment() {
        guard let recognizer else { return }
        segment += 1
        let seg = segment
        let req = makeRequest()
        lock.lock(); request = req; pcm.removeAll(keepingCapacity: true); lock.unlock()
        task = recognizer.recognitionTask(with: req) { [weak self] result, error in
            guard let self, seg == self.segment, self.continuous else { return }
            if let result {
                let text = result.bestTranscription.formattedString
                DispatchQueue.main.async { if seg == self.segment { self.onContinuous?(text) } }
                if result.isFinal { DispatchQueue.main.async { if seg == self.segment { self.onSegmentEnded?() } } }
            } else if error != nil {
                DispatchQueue.main.async { if seg == self.segment { self.onSegmentEnded?() } }
            }
        }
    }

    func stopContinuous() {
        guard continuous else { return }
        cancel()
    }
}
