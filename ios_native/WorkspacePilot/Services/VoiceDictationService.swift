import AVFoundation
import Foundation
import Observation
import Speech

/// Non-isolated permission and audio helpers kept intentionally free of `@preconcurrency`
/// and `@MainActor` so Swift 6 strict concurrency never injects a main-actor executor
/// assertion into Apple's background XPC authorization or AVAudioEngine tap callbacks.
enum VoiceAudioHelpers {
    static let targetSampleRate: Int = 16_000
    static let maxCaptureSeconds: Int = 120

    nonisolated static func requestMicrophonePermission() async -> Bool {
        await withCheckedContinuation { continuation in
            AVAudioApplication.requestRecordPermission { granted in
                continuation.resume(returning: granted)
            }
        }
    }

    nonisolated static func requestSpeechAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
    }

    nonisolated static func resolveRecognizer() -> SFSpeechRecognizer? {
        let candidates: [Locale] = [
            Locale.current,
            Locale(identifier: "zh-HK"),
            Locale(identifier: "zh-CN"),
            Locale(identifier: "en-US"),
        ]
        for locale in candidates {
            if let recognizer = SFSpeechRecognizer(locale: locale), recognizer.isAvailable {
                return recognizer
            }
        }
        for locale in candidates {
            if let recognizer = SFSpeechRecognizer(locale: locale) {
                return recognizer
            }
        }
        return SFSpeechRecognizer()
    }

    nonisolated static func isBenignSpeechError(_ error: Error?) -> Bool {
        guard let error else { return true }
        let ns = error as NSError
        // 203 = retry/session ended, 216 = canceled, 301 = request canceled, 1110 = no speech detected
        if ns.domain == "kAFAssistantErrorDomain", [203, 216, 301, 1110].contains(ns.code) {
            return true
        }
        let lower = ns.localizedDescription.lowercased()
        return lower.contains("canceled") || lower.contains("cancelled") || lower.contains("no speech")
    }

    nonisolated static func joinDictatedText(prefix: String, spoken: String) -> String {
        let trimmed = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return prefix }
        guard !prefix.isEmpty else { return trimmed }
        if needsLatinSpace(left: prefix, right: trimmed) {
            return prefix + " " + trimmed
        }
        return prefix + trimmed
    }

    private nonisolated static func needsLatinSpace(left: String, right: String) -> Bool {
        guard let a = left.unicodeScalars.last, let b = right.unicodeScalars.first else { return false }
        func isAsciiWord(_ s: UnicodeScalar) -> Bool {
            (0x30...0x39).contains(s.value) || (0x41...0x5A).contains(s.value) || (0x61...0x7A).contains(s.value)
        }
        let leftPunct = ",.!?;:".unicodeScalars.contains(a)
        return (isAsciiWord(a) || leftPunct) && isAsciiWord(b)
    }

    /// Encodes 16 kHz mono PCM16 samples into a canonical 44-byte RIFF/WAVE payload.
    nonisolated static func encodePCM16WAV(samples: [Int16], sampleRate: Int = targetSampleRate) -> Data {
        let dataSize = UInt32(samples.count * 2)
        let chunkSize = 36 + dataSize
        let byteRate = UInt32(sampleRate * 2)
        let blockAlign: UInt16 = 2
        let bitsPerSample: UInt16 = 16
        let channels: UInt16 = 1
        let rate = UInt32(sampleRate)

        var data = Data(capacity: 44 + Int(dataSize))
        func appendLE<T: FixedWidthInteger>(_ value: T) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }

        data.append(contentsOf: [0x52, 0x49, 0x46, 0x46]) // "RIFF"
        appendLE(chunkSize)
        data.append(contentsOf: [0x57, 0x41, 0x56, 0x45]) // "WAVE"
        data.append(contentsOf: [0x66, 0x6D, 0x74, 0x20]) // "fmt "
        appendLE(UInt32(16))
        appendLE(UInt16(1)) // PCM
        appendLE(channels)
        appendLE(rate)
        appendLE(byteRate)
        appendLE(blockAlign)
        appendLE(bitsPerSample)
        data.append(contentsOf: [0x64, 0x61, 0x74, 0x61]) // "data"
        appendLE(dataSize)
        samples.withUnsafeBufferPointer { ptr in
            if let base = ptr.baseAddress {
                let raw = UnsafeRawBufferPointer(start: base, count: samples.count * 2)
                data.append(contentsOf: raw)
            }
        }
        return data
    }
}

/// Thread-safe audio capture buffer & live speech recognizer coordinator.
/// Runs off `@MainActor` with zero executor-isolation assertions on audio/XPC callbacks.
private final class SpeechAudioSessionRunner: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.workspacepilot.app.voice-dictation", qos: .userInteractive)
    private var engine: AVAudioEngine?
    private var tapInstalled = false
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var active = false
    private var capturedPCM: [Int16] = []
    private var maxRMS: Float = 0
    private var lastLevelEmit: CFAbsoluteTime = 0
    private var resamplePhase: Double = 0
    private var hasSpeechFailure = false
    private var latestTranscript = ""
    private var lastLiveSampleCount = 0
    private var didNotifyMaxLength = false
    private var interruptionObserver: NSObjectProtocol?
    private let analyzer = WorkspacePilotSiriVoiceAnalyzer()
    private var lastAnalyzerTime: CFAbsoluteTime = 0
    #if targetEnvironment(simulator)
    private var simLevelTimer: DispatchSourceTimer?
    private var simStartTime: CFAbsoluteTime = 0
    #endif

    struct CapturedSnapshot: Sendable {
        let samples: [Int16]
        let maxRMS: Float
        let liveTranscript: String
        let lastLiveSampleCount: Int
        let speechFailed: Bool
    }

    func start(
        useSpeechRecognizer: Bool,
        onPartial: @escaping @Sendable (String) -> Void,
        onFinal: @escaping @Sendable (String, Bool) -> Void,
        onLevel: @escaping @Sendable (Double) -> Void,
        onLevels: @escaping @Sendable (WorkspacePilotSiriVoiceLevels) -> Void,
        onMaxDuration: @escaping @Sendable () -> Void,
        onInterrupted: @escaping @Sendable () -> Void,
        onStartFailure: @escaping @Sendable (String) -> Void
    ) {
        queue.async { [weak self] in
            guard let self else { return }
            self.teardownLocked()

            self.capturedPCM.removeAll(keepingCapacity: true)
            self.capturedPCM.reserveCapacity(VoiceAudioHelpers.targetSampleRate * 10)
            self.maxRMS = 0
            self.lastLevelEmit = 0
            self.lastAnalyzerTime = CFAbsoluteTimeGetCurrent()
            self.resamplePhase = 0
            self.hasSpeechFailure = !useSpeechRecognizer
            self.latestTranscript = ""
            self.lastLiveSampleCount = 0
            self.didNotifyMaxLength = false

            #if targetEnvironment(simulator)
            // Headless iOS Simulator has no host microphone HAL binding (audio session 0x0,
            // error -10879), so touching AVAudioEngine.inputNode deadlocks AURemoteIO::Initialize()
            // and aborts the process. Exercise real TCC authorization and active listening UI cleanly
            // with realistic 3-band speech cadence so waveform & Siri prism waves remain alive.
            self.hasSpeechFailure = false
            self.active = true
            self.simStartTime = CFAbsoluteTimeGetCurrent()
            let timer = DispatchSource.makeTimerSource(queue: self.queue)
            timer.schedule(deadline: .now(), repeating: .milliseconds(33))
            timer.setEventHandler { [weak self] in
                guard let self, self.active else { return }
                let t = CFAbsoluteTimeGetCurrent() - self.simStartTime
                let cadence = 0.28 + 0.56 * abs(sin(t * 2.4) * (0.65 + 0.35 * cos(t * 1.1)))
                let loud = Float(min(0.92, max(0.14, cadence)))
                let low = Float(min(1.0, Double(loud) * (0.62 + 0.35 * abs(sin(t * 3.1)))))
                let mid = Float(min(1.0, Double(loud) * (0.58 + 0.38 * abs(sin(t * 4.7 + 0.9)))))
                let high = Float(min(1.0, Double(loud) * (0.45 + 0.42 * abs(cos(t * 6.3 + 0.4)))))
                onLevels(WorkspacePilotSiriVoiceLevels(loudness: loud, low: low, mid: mid, high: high))
                onLevel(Double(loud))
            }
            self.simLevelTimer = timer
            timer.resume()
            #else
            do {
                let audioSession = AVAudioSession.sharedInstance()
                if (try? audioSession.setCategory(.record, mode: .default, options: [.duckOthers, .allowBluetoothHFP])) == nil {
                    try audioSession.setCategory(.record, mode: .default, options: [.duckOthers])
                }
                try audioSession.setActive(true, options: [])
                guard audioSession.isInputAvailable else {
                    try? audioSession.setActive(false, options: .notifyOthersOnDeactivation)
                    onStartFailure("未偵測到可用咪高峰。")
                    return
                }

                let engine = AVAudioEngine()
                let inputNode = engine.inputNode
                let hwFormat = inputNode.inputFormat(forBus: 0)
                guard hwFormat.sampleRate > 0, hwFormat.channelCount > 0 else {
                    try? audioSession.setActive(false, options: .notifyOthersOnDeactivation)
                    onStartFailure("未偵測到可用咪高峰。")
                    return
                }

                var speechReq: SFSpeechAudioBufferRecognitionRequest?
                if useSpeechRecognizer, let recognizer = VoiceAudioHelpers.resolveRecognizer(), recognizer.isAvailable {
                    let req = SFSpeechAudioBufferRecognitionRequest()
                    req.shouldReportPartialResults = true
                    req.requiresOnDeviceRecognition = false
                    speechReq = req
                    self.recognitionRequest = req
                    self.recognitionTask = recognizer.recognitionTask(with: req) { [weak self] result, error in
                        guard let self else { return }
                        // Extract Sendable scalars before crossing queue boundary (0 Swift 6 warnings).
                        let formatted = result?.bestTranscription.formattedString
                        let isFinal = (result?.isFinal == true)
                        let benignErr = error.map { VoiceAudioHelpers.isBenignSpeechError($0) } ?? true
                        let hasError = (error != nil)
                        if let text = formatted, !text.isEmpty {
                            self.queue.async { [weak self] in
                                guard let self, self.active else { return }
                                self.latestTranscript = text
                                self.lastLiveSampleCount = self.capturedPCM.count
                                if isFinal {
                                    onFinal(text, false)
                                } else {
                                    onPartial(text)
                                }
                            }
                        } else if hasError {
                            if !benignErr {
                                self.queue.async { [weak self] in
                                    guard let self, self.active else { return }
                                    self.hasSpeechFailure = true
                                }
                            }
                            if isFinal {
                                onFinal("", !benignErr)
                            }
                        } else if isFinal {
                            onFinal("", false)
                        }
                    }
                } else if useSpeechRecognizer {
                    self.hasSpeechFailure = true
                }

                self.interruptionObserver = NotificationCenter.default.addObserver(
                    forName: AVAudioSession.interruptionNotification,
                    object: audioSession,
                    queue: nil
                ) { note in
                    let rawType = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt)
                    if let rawType, AVAudioSession.InterruptionType(rawValue: rawType) == .began {
                        onInterrupted()
                    }
                }

                let maxSamples = VoiceAudioHelpers.targetSampleRate * VoiceAudioHelpers.maxCaptureSeconds
                // Always pass format: nil so Bluetooth/AirPods sample rate changes never raise NSException.
                inputNode.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] buffer, _ in
                    speechReq?.append(buffer)
                    guard let self else { return }
                    self.ingestBuffer(buffer, maxSamples: maxSamples, onLevel: onLevel, onLevels: onLevels, onMaxDuration: onMaxDuration)
                }
                self.tapInstalled = true
                self.engine = engine
                self.active = true

                engine.prepare()
                try engine.start()
            } catch {
                self.teardownLocked()
                onStartFailure(error.localizedDescription)
            }
            #endif
        }
    }

    func finish() async -> CapturedSnapshot {
        await withCheckedContinuation { continuation in
            queue.async { [weak self] in
                guard let self else {
                    continuation.resume(returning: CapturedSnapshot(samples: [], maxRMS: 0, liveTranscript: "", lastLiveSampleCount: 0, speechFailed: false))
                    return
                }
                let snap = CapturedSnapshot(
                    samples: self.capturedPCM,
                    maxRMS: self.maxRMS,
                    liveTranscript: self.latestTranscript,
                    lastLiveSampleCount: self.lastLiveSampleCount,
                    speechFailed: self.hasSpeechFailure
                )
                self.teardownLocked()
                continuation.resume(returning: snap)
            }
        }
    }

    func cancel() {
        queue.async { [weak self] in
            self?.teardownLocked()
        }
    }

    private func teardownLocked() {
        #if targetEnvironment(simulator)
        if let timer = simLevelTimer {
            timer.cancel()
            simLevelTimer = nil
        }
        #endif
        let wasActive = active || engine != nil || tapInstalled
        active = false
        if let obs = interruptionObserver {
            NotificationCenter.default.removeObserver(obs)
            interruptionObserver = nil
        }
        if let req = recognitionRequest {
            req.endAudio()
            recognitionRequest = nil
        }
        if let task = recognitionTask {
            task.cancel()
            recognitionTask = nil
        }
        if let eng = engine {
            if tapInstalled {
                eng.inputNode.removeTap(onBus: 0)
                tapInstalled = false
            }
            eng.stop()
            engine = nil
        } else {
            tapInstalled = false
        }
        #if !targetEnvironment(simulator)
        if wasActive {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        #endif
    }

    private func ingestBuffer(
        _ buffer: AVAudioPCMBuffer,
        maxSamples: Int,
        onLevel: @escaping @Sendable (Double) -> Void,
        onLevels: @escaping @Sendable (WorkspacePilotSiriVoiceLevels) -> Void,
        onMaxDuration: @escaping @Sendable () -> Void
    ) {
        let frameCount = Int(buffer.frameLength)
        guard frameCount > 0 else { return }
        let srcRate = buffer.format.sampleRate
        guard srcRate > 0 else { return }
        // Respect interleaved multi-channel audio (USB-C / Bluetooth mics).
        let sampleStride = buffer.format.isInterleaved ? max(1, Int(buffer.format.channelCount)) : 1

        var mono = [Float](repeating: 0, count: frameCount)
        if let floatData = buffer.floatChannelData {
            let ch0 = floatData[0]
            for i in 0..<frameCount { mono[i] = ch0[i * sampleStride] }
        } else if let int16Data = buffer.int16ChannelData {
            let ch0 = int16Data[0]
            let scale: Float = 1.0 / 32768.0
            for i in 0..<frameCount { mono[i] = Float(ch0[i * sampleStride]) * scale }
        } else if let int32Data = buffer.int32ChannelData {
            let ch0 = int32Data[0]
            let scale: Float = 1.0 / 2147483648.0
            for i in 0..<frameCount { mono[i] = Float(ch0[i * sampleStride]) * scale }
        } else {
            return
        }

        // Freeze immutable snapshot before dispatching to serial queue (zero data races).
        let monoSamples = mono
        let captureTime = CFAbsoluteTimeGetCurrent()

        queue.async { [weak self] in
            guard let self, self.active else { return }

            var sumSq: Float = 0
            for s in monoSamples { sumSq += s * s }
            let rms = sqrt(sumSq / Float(frameCount))
            if rms > self.maxRMS { self.maxRMS = rms }

            let ratio = srcRate / Double(VoiceAudioHelpers.targetSampleRate)
            var resampled: [Int16] = []
            resampled.reserveCapacity(Int(Double(frameCount) / max(ratio, 0.25)) + 2)
            var idx = self.resamplePhase
            let limit = Double(frameCount)
            while idx < limit {
                let lo = Int(idx)
                let hi = min(lo + 1, frameCount - 1)
                let frac = Float(idx - Double(lo))
                let val = monoSamples[lo] * (1 - frac) + monoSamples[hi] * frac
                let clamped = max(-1.0, min(1.0, val))
                resampled.append(Int16(clamped * 32767.0))
                idx += ratio
            }
            self.resamplePhase = idx - limit

            if self.capturedPCM.count < maxSamples {
                let remaining = maxSamples - self.capturedPCM.count
                if resampled.count <= remaining {
                    self.capturedPCM.append(contentsOf: resampled)
                } else {
                    self.capturedPCM.append(contentsOf: resampled.prefix(remaining))
                }
            }
            if self.capturedPCM.count >= maxSamples && !self.didNotifyMaxLength {
                self.didNotifyMaxLength = true
                onMaxDuration()
            }

            if (captureTime - self.lastLevelEmit) >= 0.066 {
                let elapsed = max(0.001, min(0.25, captureTime - self.lastAnalyzerTime))
                self.lastLevelEmit = captureTime
                self.lastAnalyzerTime = captureTime
                let spectral = monoSamples.withUnsafeBufferPointer { ptr in
                    self.analyzer.measure(ptr, sampleRate: srcRate, elapsed: elapsed)
                }
                onLevels(spectral)
                onLevel(Double(spectral.loudness))
            }
        }
    }
}

/// Hybrid iOS / iPadOS 27 voice dictation service:
/// - Runs live `SFSpeechRecognizer` without main-actor isolation traps (`requiresOnDeviceRecognition = false`).
/// - Captures a parallel 16 kHz mono PCM16 WAV stream and seamlessly falls back to the configured
///   OpenAI relay (`gpt-6.3-astra` `input_audio` -> `/v1/audio/transcriptions`) whenever Apple's
///   speech recognizer is unavailable, denied, or returns empty despite audible speech.
@MainActor
@Observable
final class VoiceDictationService {
    private var isStarting = false
    private(set) var isListening = false
    private(set) var isTranscribing = false
    private(set) var audioLevel: Double = 0.0
    private(set) var voiceLevels = WorkspacePilotSiriVoiceLevels()
    private(set) var liveRecognizedText: String = ""
    var active: Bool { isStarting || isListening || isTranscribing }

    private let runner = SpeechAudioSessionRunner()
    private var sessionToken: UUID?
    private var boundSessionID: UUID?
    private var prefixText: String = ""
    private var transcriptionTask: Task<Void, Never>?
    private weak var activeController: AppController?

    func start(_ controller: AppController) async {
        guard !active, let chatSessionID = controller.activeSessionID else { return }
        let token = UUID()
        sessionToken = token
        boundSessionID = chatSessionID
        prefixText = controller.composerText
        liveRecognizedText = ""
        audioLevel = 0.0
        voiceLevels = WorkspacePilotSiriVoiceLevels()
        isStarting = true
        isListening = false
        WorkspacePilotHaptics.shared.tick()

        let micGranted = await VoiceAudioHelpers.requestMicrophonePermission()
        guard sessionToken == token else { return }
        guard micGranted else {
            controller.importError = "請在系統設定允許 Workspace Pilot 使用咪高峰。"
            resetState()
            return
        }

        let speechStatus = await VoiceAudioHelpers.requestSpeechAuthorization()
        guard sessionToken == token else { return }
        let canUseSpeech = (speechStatus == .authorized)
        let hasRelayFallback = !GeneratedRelayConfig.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        if !canUseSpeech && !hasRelayFallback {
            controller.importError = "請在系統設定允許語音辨識權限。"
            resetState()
            return
        }

        isStarting = false
        isListening = true
        activeController = controller
        controller.beginVoiceLiveActivity()

        runner.start(
            useSpeechRecognizer: canUseSpeech,
            onPartial: { [weak self] text in
                Task { @MainActor in
                    guard let self, self.sessionToken == token, self.isListening,
                          controller.activeSessionID == self.boundSessionID else { return }
                    self.liveRecognizedText = text
                    controller.composerText = VoiceAudioHelpers.joinDictatedText(prefix: self.prefixText, spoken: text)
                }
            },
            onFinal: { [weak self] text, _ in
                Task { @MainActor in
                    guard let self, self.sessionToken == token, self.isListening else { return }
                    // Update live preview on pause without prematurely ending dictation.
                    if !text.isEmpty {
                        self.liveRecognizedText = text
                        if controller.activeSessionID == self.boundSessionID {
                            controller.composerText = VoiceAudioHelpers.joinDictatedText(prefix: self.prefixText, spoken: text)
                        }
                    }
                }
            },
            onLevel: { [weak self] level in
                Task { @MainActor in
                    guard let self, self.sessionToken == token, self.isListening else { return }
                    self.audioLevel = level
                }
            },
            onLevels: { [weak self] levels in
                Task { @MainActor in
                    guard let self, self.sessionToken == token, self.isListening else { return }
                    self.voiceLevels = levels
                }
            },
            onMaxDuration: { [weak self] in
                Task { @MainActor in
                    guard let self, self.sessionToken == token, self.isListening else { return }
                    await self.finishAndTranscribe(controller)
                }
            },
            onInterrupted: { [weak self] in
                Task { @MainActor in
                    guard let self, self.sessionToken == token, self.isListening else { return }
                    await self.finishAndTranscribe(controller)
                }
            },
            onStartFailure: { [weak self] message in
                Task { @MainActor in
                    guard let self, self.sessionToken == token else { return }
                    controller.importError = message
                    self.resetState()
                }
            }
        )
    }

    func finishAndTranscribe(_ controller: AppController) async {
        guard isListening, let token = sessionToken else { return }
        let targetSessionID = boundSessionID
        let basePrefix = prefixText
        let existingLive = liveRecognizedText

        isListening = false
        audioLevel = 0.0
        voiceLevels = WorkspacePilotSiriVoiceLevels()
        let snap = await runner.finish()
        activeController?.endVoiceLiveActivity()
        guard sessionToken == token else { return }

        let finalLive = existingLive.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? snap.liveTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
            : existingLive.trimmingCharacters(in: .whitespacesAndNewlines)

        let unTranscribedTail = snap.speechFailed && (snap.samples.count - snap.lastLiveSampleCount) > VoiceAudioHelpers.targetSampleRate

        if !finalLive.isEmpty && !unTranscribedTail {
            writeTranscript(finalLive, prefix: basePrefix, targetSessionID: targetSessionID, to: controller)
            WorkspacePilotHaptics.shared.tick()
            resetState()
            return
        }

        // Fall back to OpenAI relay audio transcription if >= 0.35s audible speech was captured.
        let minSamples = Int(Double(VoiceAudioHelpers.targetSampleRate) * 0.35)
        let hasRelayKey = !GeneratedRelayConfig.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard hasRelayKey, snap.samples.count >= minSamples, snap.maxRMS >= 0.004 else {
            if !finalLive.isEmpty {
                writeTranscript(finalLive, prefix: basePrefix, targetSessionID: targetSessionID, to: controller)
                WorkspacePilotHaptics.shared.tick()
            } else {
                #if !targetEnvironment(simulator)
                controller.importError = "未偵測到清晰語音，請靠近咪高峰再試。"
                #endif
            }
            resetState()
            return
        }

        isTranscribing = true
        let wav = VoiceAudioHelpers.encodePCM16WAV(samples: snap.samples)
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let transcript = try await OpenAIRelayClient.shared.transcribeAudioWAV(
                    wav,
                    baseURL: GeneratedRelayConfig.baseURL,
                    apiKey: GeneratedRelayConfig.apiKey
                )
                guard !Task.isCancelled, self.sessionToken == token else { return }
                let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
                let chosen = trimmed.isEmpty ? finalLive : trimmed
                if !chosen.isEmpty {
                    self.writeTranscript(chosen, prefix: basePrefix, targetSessionID: targetSessionID, to: controller)
                    WorkspacePilotHaptics.shared.tick()
                } else {
                    controller.importError = "未能聽清語音內容，請再試一次。"
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, self.sessionToken == token else { return }
                if !finalLive.isEmpty {
                    self.writeTranscript(finalLive, prefix: basePrefix, targetSessionID: targetSessionID, to: controller)
                    WorkspacePilotHaptics.shared.tick()
                } else {
                    controller.importError = error.localizedDescription
                }
            }
            self.resetState()
        }
        transcriptionTask = task
        await task.value
    }

    private func writeTranscript(_ text: String, prefix: String, targetSessionID: UUID?, to controller: AppController) {
        let merged = VoiceAudioHelpers.joinDictatedText(prefix: prefix, spoken: text)
        if controller.activeSessionID == targetSessionID {
            controller.composerText = merged
        } else if let targetSessionID {
            controller.setDraftText(merged, for: targetSessionID)
        }
    }

    func cancel() {
        cancel(restoring: nil)
    }

    func cancel(restoring controller: AppController?) {
        guard active || sessionToken != nil else { return }
        if let controller,
           let targetID = boundSessionID,
           controller.activeSessionID == targetID {
            controller.composerText = prefixText
            WorkspacePilotHaptics.shared.tick()
        }
        sessionToken = nil
        transcriptionTask?.cancel()
        transcriptionTask = nil
        runner.cancel()
        resetState()
    }

    private func resetState() {
        transcriptionTask?.cancel()
        transcriptionTask = nil
        let controllerToEnd = activeController
        activeController = nil
        controllerToEnd?.endVoiceLiveActivity()
        sessionToken = nil
        boundSessionID = nil
        prefixText = ""
        liveRecognizedText = ""
        isStarting = false
        isListening = false
        isTranscribing = false
        audioLevel = 0.0
        voiceLevels = WorkspacePilotSiriVoiceLevels()
    }
}
