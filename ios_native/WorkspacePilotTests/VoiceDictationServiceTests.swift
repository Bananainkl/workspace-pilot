import Foundation
import Speech
import XCTest
@testable import WorkspacePilot

final class VoiceDictationServiceTests: XCTestCase {
    func testEncodePCM16WAVHeaderAndLength() {
        let samples: [Int16] = [0, 1200, -1200, 32767, -32768]
        let wav = VoiceAudioHelpers.encodePCM16WAV(samples: samples, sampleRate: 16_000)

        XCTAssertEqual(wav.count, 44 + samples.count * 2)
        XCTAssertEqual(String(data: wav.subdata(in: 0..<4), encoding: .ascii), "RIFF")
        XCTAssertEqual(String(data: wav.subdata(in: 8..<12), encoding: .ascii), "WAVE")
        XCTAssertEqual(String(data: wav.subdata(in: 12..<16), encoding: .ascii), "fmt ")
        XCTAssertEqual(String(data: wav.subdata(in: 36..<40), encoding: .ascii), "data")

        let dataSize = wav.subdata(in: 40..<44).withUnsafeBytes { $0.load(as: UInt32.self).littleEndian }
        XCTAssertEqual(dataSize, UInt32(samples.count * 2))

        let sampleRate = wav.subdata(in: 24..<28).withUnsafeBytes { $0.load(as: UInt32.self).littleEndian }
        XCTAssertEqual(sampleRate, 16_000)
    }

    func testBenignCancellationErrorsAreFiltered() {
        let canceled = NSError(domain: "kAFAssistantErrorDomain", code: 216, userInfo: nil)
        let noSpeech = NSError(domain: "kAFAssistantErrorDomain", code: 1110, userInfo: nil)
        let genericCanceled = NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: "Request was cancelled"])
        let realFailure = NSError(domain: "kAFAssistantErrorDomain", code: 1700, userInfo: [NSLocalizedDescriptionKey: "Audio route lost"])

        XCTAssertTrue(VoiceAudioHelpers.isBenignSpeechError(nil))
        XCTAssertTrue(VoiceAudioHelpers.isBenignSpeechError(canceled))
        XCTAssertTrue(VoiceAudioHelpers.isBenignSpeechError(noSpeech))
        XCTAssertTrue(VoiceAudioHelpers.isBenignSpeechError(genericCanceled))
        XCTAssertFalse(VoiceAudioHelpers.isBenignSpeechError(realFailure))
    }

    func testJoinDictatedTextSpacingRules() {
        XCTAssertEqual(VoiceAudioHelpers.joinDictatedText(prefix: "", spoken: "你好"), "你好")
        XCTAssertEqual(VoiceAudioHelpers.joinDictatedText(prefix: "請問", spoken: "交付流程"), "請問交付流程")
        XCTAssertEqual(VoiceAudioHelpers.joinDictatedText(prefix: "Hello", spoken: "world"), "Hello world")
        XCTAssertEqual(VoiceAudioHelpers.joinDictatedText(prefix: "Hello,", spoken: "project"), "Hello, project")
        XCTAssertEqual(VoiceAudioHelpers.joinDictatedText(prefix: "原文", spoken: "   "), "原文")
    }

    func testNonIsolatedCallbackDoesNotTriggerMainActorIsolationCrash() {
        let exp = expectation(description: "Background queue invocation completes safely")
        DispatchQueue.global(qos: .userInitiated).async {
            let wav = VoiceAudioHelpers.encodePCM16WAV(samples: [Int16](repeating: 42, count: 160))
            XCTAssertEqual(wav.count, 44 + 320)
            let recognizer = VoiceAudioHelpers.resolveRecognizer()
            _ = recognizer?.locale
            exp.fulfill()
        }
        wait(for: [exp], timeout: 5.0)
    }

    @MainActor
    func testCancelWhenIdleIsSafeAndIdempotent() {
        let service = VoiceDictationService()
        XCTAssertFalse(service.active)
        XCTAssertFalse(service.isListening)
        XCTAssertFalse(service.isTranscribing)
        XCTAssertEqual(service.liveRecognizedText, "")
        service.cancel()
        service.cancel(restoring: nil)
        XCTAssertFalse(service.active)
        XCTAssertEqual(service.audioLevel, 0.0)
        XCTAssertEqual(service.liveRecognizedText, "")
    }
}
