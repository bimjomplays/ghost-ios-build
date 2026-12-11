import AudioToolbox
import AVFoundation
import Foundation
import Speech
import UIKit

// a72: the composer's mic is dictation, the way GupWorks' phone app does it (gupworks3 mobile/ios/Sources/Voice.swift,
// VoiceFeedback.swift, GupKit VoiceLogic.swift). The phone records AAC (16 kHz mono) with a level meter for the
// waveform; the owner's PC turns it into text with whisper-cli large-v3-turbo on its GPU (the ghost-notify relay's
// POST /v1/voice, reached over Tailscale only, relay 1.10.0+); when that PC isn't there (friends, or the owner away
// from his tailnet) the iPhone does it itself with Apple's on-device speech. The audio goes nowhere else, and the
// recording is deleted as soon as it is text (or cancelled).

/// What a press on the mic does, as GupWorks' MicPress: a quick tap starts a recording that stays on; a hold is
/// push-to-talk and letting go puts the words in the box.
struct GhostMicPress {
    static let hold: TimeInterval = 0.3

    enum Action: Equatable { case start, keep, insert, nothing }

    private var downAt: Date?
    private var startedHere = false

    var isDown: Bool { downAt != nil }

    mutating func down(at t: Date, recording: Bool) -> Action {
        guard downAt == nil else { return .nothing }
        downAt = t
        startedHere = !recording
        return recording ? .nothing : .start
    }

    /// recording: tap again (or ■) = stop and insert
    mutating func up(at t: Date, recording: Bool) -> Action {
        guard let d = downAt else { return recording ? .insert : .start }
        downAt = nil
        if !startedHere { return recording ? .insert : .nothing }
        guard recording else { return .nothing }
        return t.timeIntervalSince(d) > Self.hold ? .insert : .keep
    }

    mutating func reset() { downAt = nil; startedHere = false }
}

enum GhostVoiceMath {
    /// a meter reading (dBFS) as a bar height 0…1: -55 dB (room hiss) … -10 dB (loud speech)
    static func level(db: Float) -> Float {
        guard db.isFinite else { return 0 }
        return min(1, max(0, (db + 55) / 45))
    }

    static func clock(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds))
        return "\(s / 60):" + String(format: "%02d", s % 60)
    }

    /// the words said, after what's already in the box
    static func merge(_ draft: String, _ said: String) -> String {
        let said = said.trimmingCharacters(in: .whitespacesAndNewlines)
        let draft = draft.trimmingCharacters(in: .whitespaces)
        if said.isEmpty { return draft }
        if draft.isEmpty { return said }
        return draft.hasSuffix("\n") ? draft + said : draft + " " + said
    }
}

@MainActor
final class GhostDictation {
    enum Phase: String { case idle, recording, transcribing }
    enum Source: String { case pc, phone, demo }

    struct Route: Equatable {
        var url: URL
        var token: String
    }

    struct Transcript {
        var text: String
        var source: Source
        var why: String?
    }

    static let shared = GhostDictation()
    static let barEvery: TimeInterval = 0.12
    static let maxSeconds: TimeInterval = 300

    /// the owner's PC (ui.js passes it on from the relay's "voice" control message); nil = Apple on-device only
    var route: Route?
    /// simulator demo: the fixture clip stands in for the microphone (App.swift sets it, simulator only)
    var demoClip: URL?

    private(set) var phase: Phase = .idle
    private(set) var levels: [Float] = []
    private(set) var elapsed: TimeInterval = 0
    /// a short line for the composer: "Transcribed on this iPhone", "No microphone"...
    private(set) var note: String?
    var press = GhostMicPress()

    private var observers: [UUID: () -> Void] = [:]
    private var recorder: AVAudioRecorder?
    private var file: URL?
    private var started = Date()
    private var meterTimer: Timer?
    private var job: Task<Transcript?, Never>?
    private var pcCheck: Task<Bool, Never>?
    private var finishing = false
    private var peak: Float = 0
    private var lastBar: TimeInterval = 0
    private var noteTimer: Timer?
    private static var preparedPhone = false
    private let impact = UIImpactFeedbackGenerator(style: .medium)
    private let notice = UINotificationFeedbackGenerator()

    @discardableResult
    func observe(_ f: @escaping () -> Void) -> UUID {
        let id = UUID()
        observers[id] = f
        return id
    }
    func stopObserving(_ id: UUID) { observers[id] = nil }
    private func changed() { for f in observers.values { f() } }

    func prepareHaptics() { impact.prepare(); notice.prepare() }

    // MARK: recording

    func start() async {
        guard phase == .idle else { return }
        note = nil
        levels = []
        elapsed = 0
        peak = 0
        lastBar = 0
        if demoClip != nil {
            impact.impactOccurred()
            begin()
            return
        }
        guard await Self.micAllowed() else {
            fail("Ghost can't use the microphone. Allow it in Settings › Ghost.")
            return
        }
        guard phase == .idle else { return }
        // the haptic now (iOS mutes haptics once the microphone is on), the microphone right after, and the chime as it
        // starts (it stays in the recording; whisper ignores it, measured in GupWorks a194)
        impact.impactOccurred()
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
            try? session.setAllowHapticsAndSystemSoundsDuringRecording(true)
            try session.setActive(true)
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("dictation-\(UUID().uuidString).m4a")
            let settings: [String: Any] = [
                AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
                AVSampleRateKey: 16_000.0,
                AVNumberOfChannelsKey: 1,
                AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
            ]
            let r = try AVAudioRecorder(url: url, settings: settings)
            r.isMeteringEnabled = true
            guard r.prepareToRecord(), r.record() else {
                try? FileManager.default.removeItem(at: url)
                endSession()
                fail("The microphone didn't start.")
                return
            }
            recorder = r
            file = url
            AudioServicesPlaySystemSound(1113) // begin_record
        } catch {
            endSession()
            fail("The microphone didn't start.")
            return
        }
        if let route {
            pcCheck = Task { await Self.hello(route) }
        }
        if !Self.preparedPhone {
            Self.preparedPhone = true
            Task.detached(priority: .utility) { await GhostOnDeviceSpeech.prepare() }
        }
        begin()
    }

    /// asks once; a "no" is remembered by iOS and only Settings changes it
    private static func micAllowed() async -> Bool {
        if #available(iOS 17.0, *) {
            if AVAudioApplication.shared.recordPermission == .granted { return true }
            return await AVAudioApplication.requestRecordPermission()
        }
        let s = AVAudioSession.sharedInstance()
        if s.recordPermission == .granted { return true }
        return await withCheckedContinuation { c in s.requestRecordPermission { c.resume(returning: $0) } }
    }

    private func begin() {
        started = Date()
        phase = .recording
        meterTimer?.invalidate()
        meterTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        changed()
    }

    private func tick() {
        guard phase == .recording else { return }
        elapsed = Date().timeIntervalSince(started)
        let level: Float
        if demoClip != nil {
            let t = elapsed // a made-up voice for the simulator demo
            level = Float(max(0.08, min(1, 0.45 + 0.35 * sin(t * 9.1) * sin(t * 2.3 + 1) + 0.2 * sin(t * 23))))
        } else if let r = recorder {
            r.updateMeters()
            level = GhostVoiceMath.level(db: r.averagePower(forChannel: 0))
        } else { level = 0 }
        peak = max(peak, level)
        if elapsed - lastBar >= Self.barEvery {
            lastBar = elapsed
            levels.append(peak)
            peak = 0
            if levels.count > 160 { levels.removeFirst(levels.count - 160) }
        }
        if elapsed >= Self.maxSeconds { stopRecording() }
        changed()
    }

    /// Stops and turns the recording into text: the PC first, the iPhone when the PC can't. nil when cancelled/failed.
    func finish() async -> Transcript? {
        guard !finishing else { return nil }
        if phase == .recording { stopRecording() }
        guard phase == .transcribing, let job else { return nil }
        finishing = true
        defer { finishing = false }
        let result = await job.value
        if self.job == job {
            self.job = nil
            phase = .idle
            press.reset()
            changed()
        }
        return result
    }

    private func stopRecording() {
        guard phase == .recording else { return }
        meterTimer?.invalidate()
        meterTimer = nil
        elapsed = Date().timeIntervalSince(started)
        recorder?.stop()
        recorder = nil
        endSession()
        phase = .transcribing
        if demoClip == nil { AudioServicesPlaySystemSound(1114) } // end_record
        impact.impactOccurred()
        let url = file
        file = nil
        let check = pcCheck
        pcCheck = nil
        let seconds = elapsed
        let demo = demoClip
        job = Task { [weak self] in
            // the recording goes once it's text, whatever happened
            defer { if let url { try? FileManager.default.removeItem(at: url) } }
            guard let self else { return nil }
            if let demo { return await self.transcribeDemo(demo) }
            return await self.transcribe(url, seconds: seconds, check: check)
        }
        changed()
    }

    private func transcribe(_ url: URL?, seconds: TimeInterval, check: Task<Bool, Never>?) async -> Transcript? {
        guard let url else { return nil }
        if seconds < 0.25 { return Transcript(text: "", source: .pc) }
        var why = "your PC isn't set up for dictation"
        if let route {
            let reachable = await check?.value ?? false
            if reachable {
                do {
                    let text = try await Self.post(route, try Data(contentsOf: url))
                    if Task.isCancelled { return nil }
                    return Transcript(text: text, source: .pc)
                } catch {
                    if Task.isCancelled { return nil }
                    why = (error as? PCError)?.text ?? "your PC couldn't be reached"
                }
            } else { why = "your PC couldn't be reached" }
        }
        do {
            let text = try await GhostOnDeviceSpeech.transcribe(url)
            if Task.isCancelled { return nil }
            return Transcript(text: text, source: .phone, why: route == nil ? nil : why)
        } catch {
            if Task.isCancelled { return nil }
            fail("Couldn't turn that into text: " + GhostOnDeviceSpeech.describe(error) + ".")
            return nil
        }
    }

    /// the simulator demo: the fixture clip through Apple's real on-device transcriber, or (no model on the runner) a
    /// stand-in with the fixture's words
    private func transcribeDemo(_ clip: URL) async -> Transcript? {
        try? await Task.sleep(for: .milliseconds(400))
        if Task.isCancelled { return nil }
        if let text = try? await GhostOnDeviceSpeech.transcribe(clip), !text.isEmpty { return Transcript(text: text, source: .phone) }
        try? await Task.sleep(for: .milliseconds(500))
        if Task.isCancelled { return nil }
        return Transcript(text: "Hello Ghost. This is a test of dictation.", source: .demo)
    }

    /// ✕: nothing is kept
    func cancel() {
        meterTimer?.invalidate()
        meterTimer = nil
        job?.cancel()
        job = nil
        pcCheck?.cancel()
        pcCheck = nil
        if let r = recorder {
            r.stop()
            r.deleteRecording()
        }
        recorder = nil
        if let url = file { try? FileManager.default.removeItem(at: url) }
        file = nil
        if phase == .recording { endSession() }
        phase = .idle
        press.reset()
        changed()
    }

    private func endSession() {
        if demoClip != nil { return }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func fail(_ text: String) {
        notice.notificationOccurred(.error)
        show(text)
    }

    func show(_ text: String, seconds: Double = 5) {
        note = text
        noteTimer?.invalidate()
        noteTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.note == text else { return }
                self.note = nil
                self.changed()
            }
        }
        changed()
    }

    // MARK: the owner's PC (ghost-notify relay 1.10.0: GET /v1/voice/hello, POST /v1/voice)

    struct PCError: Error { let text: String }

    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 30
        c.urlCache = nil
        c.httpCookieStorage = nil
        return URLSession(configuration: c)
    }()

    static func hello(_ route: Route) async -> Bool {
        var req = URLRequest(url: route.url.appendingPathComponent("v1/voice/hello"), timeoutInterval: 2.5)
        req.setValue("Bearer " + route.token, forHTTPHeaderField: "Authorization")
        guard let (data, resp) = try? await session.data(for: req), (resp as? HTTPURLResponse)?.statusCode == 200,
              let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return j["ok"] as? Bool == true && j["engine"] as? Bool != false
    }

    static func post(_ route: Route, _ audio: Data) async throws -> String {
        var req = URLRequest(url: route.url.appendingPathComponent("v1/voice"), timeoutInterval: 30)
        req.httpMethod = "POST"
        req.setValue("Bearer " + route.token, forHTTPHeaderField: "Authorization")
        req.setValue("audio/mp4", forHTTPHeaderField: "Content-Type")
        let (data, resp) = try await session.upload(for: req, from: audio)
        let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard (resp as? HTTPURLResponse)?.statusCode == 200, let text = j?["text"] as? String else {
            throw PCError(text: (j?["error"] as? String).map { "the PC said: " + $0 } ?? "your PC couldn't transcribe it")
        }
        return text
    }
}

/// Apple's on-device speech to text. iOS 26: SpeechAnalyzer (SpeechTranscriber where the iPhone has it, else
/// DictationTranscriber); the model is fetched once while online. Older iOS: SFSpeechRecognizer, on-device only (a
/// recognizer that would send the audio to Apple's servers is refused: audio only ever goes to the owner's PC).
enum GhostOnDeviceSpeech {
    enum Failure: Error { case notInstalled, noOnDevice, denied }

    static func prepare() async {
        if #available(iOS 26.0, *) { await Modern.prepare() }
    }

    static func transcribe(_ url: URL) async throws -> String {
        if #available(iOS 26.0, *) { return try await Modern.transcribe(url) }
        return try await legacy(url)
    }

    static func describe(_ error: Error) -> String {
        switch error {
        case Failure.notInstalled: return "this iPhone's speech model isn't downloaded yet (connect to the internet once)"
        case Failure.noOnDevice: return "this iPhone can't do it offline"
        case Failure.denied: return "speech recognition is off for Ghost in Settings"
        default: return "this iPhone couldn't either"
        }
    }

    private static func legacy(_ url: URL) async throws -> String {
        let status: SFSpeechRecognizerAuthorizationStatus = await withCheckedContinuation { c in
            SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0) }
        }
        guard status == .authorized else { throw Failure.denied }
        guard let r = SFSpeechRecognizer(locale: Locale.current) ?? SFSpeechRecognizer(locale: Locale(identifier: "en_US")),
              r.supportsOnDeviceRecognition else { throw Failure.noOnDevice }
        let req = SFSpeechURLRecognitionRequest(url: url)
        req.requiresOnDeviceRecognition = true
        req.shouldReportPartialResults = false
        return try await withCheckedThrowingContinuation { c in
            var done = false
            r.recognitionTask(with: req) { result, error in
                if done { return }
                if let error { done = true; c.resume(throwing: error); return }
                if let result, result.isFinal { done = true; c.resume(returning: result.bestTranscription.formattedString) }
            }
        }
    }

    @available(iOS 26.0, *)
    private enum Modern {
        static func language() async -> Locale {
            if let l = await SpeechTranscriber.supportedLocale(equivalentTo: Locale.current),
               l.language.languageCode == Locale.current.language.languageCode { return l }
            return await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en_US")) ?? Locale(identifier: "en_US")
        }

        static func prepare() async {
            guard SpeechTranscriber.isAvailable else { return }
            let locale = await language()
            let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
            _ = try? await AssetInventory.reserve(locale: locale)
            if let request = try? await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                try? await request.downloadAndInstall()
            }
        }

        static func transcribe(_ url: URL) async throws -> String {
            let locale = await language()
            if SpeechTranscriber.isAvailable {
                let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
                try await install([transcriber], locale: locale)
                let analyzer = SpeechAnalyzer(modules: [transcriber])
                async let words = transcriber.results.reduce(into: AttributedString()) { acc, r in if r.isFinal { acc += r.text } }
                try await analyze(analyzer, url)
                return text(try await words)
            }
            let transcriber = DictationTranscriber(locale: locale, preset: .longDictation)
            try await install([transcriber], locale: locale)
            let analyzer = SpeechAnalyzer(modules: [transcriber])
            async let words = transcriber.results.reduce(into: AttributedString()) { acc, r in if r.isFinal { acc += r.text } }
            try await analyze(analyzer, url)
            return text(try await words)
        }

        private static func analyze(_ analyzer: SpeechAnalyzer, _ url: URL) async throws {
            do {
                let file = try AVAudioFile(forReading: url)
                if let last = try await analyzer.analyzeSequence(from: file) {
                    try await analyzer.finalizeAndFinish(through: last)
                } else {
                    await analyzer.cancelAndFinishNow()
                }
            } catch {
                await analyzer.cancelAndFinishNow()
                throw error
            }
        }

        private static func text(_ words: AttributedString) -> String {
            String(words.characters).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        private static func install(_ modules: [any SpeechModule], locale: Locale) async throws {
            _ = try? await AssetInventory.reserve(locale: locale)
            if let request = try await AssetInventory.assetInstallationRequest(supporting: modules) {
                do { try await request.downloadAndInstall() } catch { throw Failure.notInstalled }
            }
            guard await AssetInventory.status(forModules: modules) == .installed else { throw Failure.notInstalled }
        }
    }
}
