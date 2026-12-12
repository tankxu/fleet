import Foundation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

// MARK: - Fixtures

private enum SpeechFixture {
    /// A RIFF/WAVE file. `dataSizeOverride` writes a different declared data
    /// size (streaming recorders write 0 or 0xFFFFFFFF).
    static func wav(
        samples: [Int16],
        sampleRate: UInt32 = 16_000,
        channels: UInt16 = 1,
        bitsPerSample: UInt16 = 16,
        formatTag: UInt16 = 1,
        extensible: Bool = false,
        dataSizeOverride: UInt32? = nil,
        extraChunk: Bool = false
    ) -> Data {
        var body = Data()
        for sample in samples {
            body.append(le16(UInt16(bitPattern: sample)))
        }
        var fmt = Data()
        fmt.append(le16(extensible ? 0xFFFE : formatTag))
        fmt.append(le16(channels))
        fmt.append(le32(sampleRate))
        let blockAlign = channels * bitsPerSample / 8
        fmt.append(le32(sampleRate * UInt32(blockAlign)))
        fmt.append(le16(blockAlign))
        fmt.append(le16(bitsPerSample))
        if extensible {
            fmt.append(le16(22))
            fmt.append(le16(bitsPerSample))
            fmt.append(le32(0))
            fmt.append(le16(formatTag))
            fmt.append(Data([0x00, 0x00, 0x00, 0x00, 0x10, 0x00, 0x80, 0x00, 0x00, 0xAA, 0x00, 0x38, 0x9B, 0x71]))
        }
        var chunks = Data()
        chunks.append(contentsOf: Array("fmt ".utf8))
        chunks.append(le32(UInt32(fmt.count)))
        chunks.append(fmt)
        if extraChunk {
            // An odd-sized LIST chunk exercises pad-byte skipping.
            chunks.append(contentsOf: Array("LIST".utf8))
            chunks.append(le32(3))
            chunks.append(Data([1, 2, 3, 0]))
        }
        chunks.append(contentsOf: Array("data".utf8))
        chunks.append(le32(dataSizeOverride ?? UInt32(body.count)))
        chunks.append(body)
        var file = Data()
        file.append(contentsOf: Array("RIFF".utf8))
        file.append(le32(UInt32(4 + chunks.count)))
        file.append(contentsOf: Array("WAVE".utf8))
        file.append(chunks)
        return file
    }

    static func tone(seconds: Double, sampleRate: Double = 16_000) -> [Int16] {
        (0..<Int(seconds * sampleRate)).map { index in
            Int16(8_000 * sin(2 * Double.pi * 440 * Double(index) / sampleRate))
        }
    }

    private static func le16(_ value: UInt16) -> Data {
        Data([UInt8(value & 0xFF), UInt8(value >> 8)])
    }

    private static func le32(_ value: UInt32) -> Data {
        Data((0..<4).map { UInt8((value >> (8 * UInt32($0))) & 0xFF) })
    }
}

private func expectSpeechError(
    _ code: String,
    sourceLocation: SourceLocation = #_sourceLocation,
    _ body: () throws -> Void
) {
    do {
        try body()
        Issue.record("expected \(code)", sourceLocation: sourceLocation)
    } catch let error as MobileSpeechTranscriptionError {
        #expect(error.code == code, sourceLocation: sourceLocation)
    } catch {
        Issue.record("unexpected error \(error)", sourceLocation: sourceLocation)
    }
}

// MARK: - WAV decoding

struct MobileSpeechWAVDecoderTests {
    @Test func decodesMono16BitPCM() throws {
        let audio = try MobileSpeechWAVDecoder.decode(SpeechFixture.wav(samples: [0, 1, -1, .max, .min]))
        #expect(audio.sampleRate == 16_000)
        #expect(audio.samples == [0, 1, -1, .max, .min])
    }

    @Test func downmixesStereoAndSkipsUnknownChunks() throws {
        let audio = try MobileSpeechWAVDecoder.decode(
            SpeechFixture.wav(samples: [100, 300, -200, -400], sampleRate: 44_100, channels: 2, extraChunk: true)
        )
        #expect(audio.sampleRate == 44_100)
        #expect(audio.samples == [200, -300])
    }

    @Test func acceptsExtensibleHeaderAndStreamingDataSizes() throws {
        let samples: [Int16] = [5, 6, 7, 8]
        for size in [UInt32(0), 0xFFFF_FFFF] {
            let audio = try MobileSpeechWAVDecoder.decode(
                SpeechFixture.wav(samples: samples, extensible: true, dataSizeOverride: size)
            )
            #expect(audio.samples == samples)
        }
    }

    @Test func rejectsWhatTheRecognizerCannotTake() {
        expectSpeechError("invalid_audio") { _ = try MobileSpeechWAVDecoder.decode(Data("hello".utf8)) }
        expectSpeechError("invalid_audio") {
            _ = try MobileSpeechWAVDecoder.decode(SpeechFixture.wav(samples: [1, 2], bitsPerSample: 8))
        }
        expectSpeechError("invalid_audio") {
            _ = try MobileSpeechWAVDecoder.decode(SpeechFixture.wav(samples: [1, 2], formatTag: 3))
        }
        expectSpeechError("invalid_audio") {
            _ = try MobileSpeechWAVDecoder.decode(SpeechFixture.wav(samples: [1, 2], sampleRate: 96_000))
        }
    }
}

// MARK: - Request validation

struct MobileSpeechTranscriptionRequestTests {
    private let oneSecond = SpeechFixture.wav(samples: SpeechFixture.tone(seconds: 1))

    @Test func defaultsToChineseAndAcceptsURLSafeUnpaddedBase64() throws {
        let urlSafe = oneSecond.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let request = try MobileSpeechTranscriptionRequest.parse(audioBase64: urlSafe, locale: nil, hints: nil)
        #expect(request.localeIdentifier == "zh-CN")
        #expect(request.audio.durationMilliseconds == 1000)
        #expect(request.hints.isEmpty)
    }

    @Test func normalizesLocaleAndHints() throws {
        let request = try MobileSpeechTranscriptionRequest.parse(
            audioBase64: oneSecond.base64EncodedString(),
            locale: " en_US ",
            hints: [" cargo ", "", "git rebase"]
        )
        #expect(request.localeIdentifier == "en-US")
        #expect(request.hints == ["cargo", "git rebase"])
    }

    @Test func rejectsBadParamsWithStableCodes() {
        let valid = oneSecond.base64EncodedString()
        expectSpeechError("invalid_params") { _ = try MobileSpeechTranscriptionRequest.parse(audioBase64: nil, locale: nil, hints: nil) }
        expectSpeechError("invalid_params") { _ = try MobileSpeechTranscriptionRequest.parse(audioBase64: "%%%%", locale: nil, hints: nil) }
        expectSpeechError("invalid_params") { _ = try MobileSpeechTranscriptionRequest.parse(audioBase64: valid, locale: "zh CN", hints: nil) }
        expectSpeechError("invalid_params") {
            _ = try MobileSpeechTranscriptionRequest.parse(
                audioBase64: valid,
                locale: nil,
                hints: Array(repeating: "x", count: MobileSpeechTranscriptionLimits.maximumHintCount + 1)
            )
        }
        expectSpeechError("audio_too_large") {
            _ = try MobileSpeechTranscriptionRequest.parse(
                audioBase64: String(repeating: "A", count: MobileSpeechTranscriptionLimits.maximumBase64Length + 4),
                locale: nil,
                hints: nil
            )
        }
    }

    @Test func enforcesDurationLimits() {
        let tooLong = SpeechFixture.wav(samples: SpeechFixture.tone(seconds: 61, sampleRate: 8_000), sampleRate: 8_000)
        expectSpeechError("audio_too_long") {
            _ = try MobileSpeechTranscriptionRequest.parse(audioBase64: tooLong.base64EncodedString(), locale: nil, hints: nil)
        }
        let tooShort = SpeechFixture.wav(samples: SpeechFixture.tone(seconds: 0.05))
        expectSpeechError("audio_too_short") {
            _ = try MobileSpeechTranscriptionRequest.parse(audioBase64: tooShort.base64EncodedString(), locale: nil, hints: nil)
        }
    }

    @Test func tidiesSpacingAroundChinesePunctuation() {
        #expect(MobileSpeechTranscriptText.normalize(["帮我看一下 ，", "然后跑测试 。  "]) == "帮我看一下，然后跑测试。")
        #expect(MobileSpeechTranscriptText.normalize([" run  git status"]) == "run git status")
    }
}

// MARK: - Service

private struct FixedSpeechEngine: MobileSpeechTranscribing {
    var output: Result<MobileSpeechEngineOutput, MobileSpeechTranscriptionError>
    var delayNanoseconds: UInt64 = 0

    func transcribe(audio: MobileSpeechPCMAudio, localeIdentifier: String, hints: [String]) async throws -> MobileSpeechEngineOutput {
        if delayNanoseconds > 0 {
            try? await Task.sleep(nanoseconds: delayNanoseconds)
        }
        return try output.get()
    }
}

struct MobileSpeechTranscriptionServiceTests {
    private let audioBase64 = SpeechFixture.wav(samples: SpeechFixture.tone(seconds: 1.5)).base64EncodedString()

    @Test func returnsTheWireResult() async throws {
        let service = MobileSpeechTranscriptionService(engine: FixedSpeechEngine(
            output: .success(.init(text: "你好 world", localeIdentifier: "zh-CN", engine: "fake"))
        ))
        let transcript = try await service.transcribe(audioBase64: audioBase64, locale: nil, hints: nil).get()
        #expect(transcript.text == "你好 world")
        #expect(transcript.localeIdentifier == "zh-CN")
        #expect(transcript.durationMilliseconds == 1500)
        let payload = transcript.wirePayload
        #expect(payload["text"] as? String == "你好 world")
        #expect(payload["locale"] as? String == "zh-CN")
        #expect(payload["duration_ms"] as? Int == 1500)
        #expect(payload["engine"] as? String == "fake")
        #expect(payload["processing_ms"] is Int)
    }

    @Test func refusesASecondConcurrentRequest() async {
        let service = MobileSpeechTranscriptionService(engine: FixedSpeechEngine(
            output: .success(.init(text: "slow", localeIdentifier: "zh-CN", engine: "fake")),
            delayNanoseconds: 500_000_000
        ))
        let audio = audioBase64
        async let first = service.transcribe(audioBase64: audio, locale: nil, hints: nil)
        try? await Task.sleep(nanoseconds: 100_000_000)
        let second = await service.transcribe(audioBase64: audio, locale: nil, hints: nil)
        if case let .failure(error) = second {
            #expect(error.code == "busy")
            #expect(error.isRetryable)
        } else {
            Issue.record("expected busy")
        }
        if case .failure = await first {
            Issue.record("first request should succeed")
        }
    }

    @Test func timesOutAHungEngine() async {
        let service = MobileSpeechTranscriptionService(
            engine: FixedSpeechEngine(
                output: .success(.init(text: "late", localeIdentifier: "zh-CN", engine: "fake")),
                delayNanoseconds: 5_000_000_000
            ),
            timeoutSeconds: 0.2
        )
        let result = await service.transcribe(audioBase64: audioBase64, locale: nil, hints: nil)
        guard case let .failure(error) = result else {
            Issue.record("expected a timeout")
            return
        }
        #expect(error.code == "transcription_timeout")
    }

    @Test func passesEngineErrorCodesThrough() async {
        let service = MobileSpeechTranscriptionService(engine: FixedSpeechEngine(
            output: .failure(.init("unsupported_locale", "nope"))
        ))
        let result = await service.transcribe(audioBase64: audioBase64, locale: "xx-YY", hints: nil)
        guard case let .failure(error) = result else {
            Issue.record("expected unsupported_locale")
            return
        }
        #expect(error.code == "unsupported_locale")
    }

    @Test @MainActor func mobileRPCDispatchesSpeechMethods() async {
        let response = await TerminalController.shared.mobileHostHandleRPC(
            MobileHostRPCRequest(
                id: "speech-1",
                method: MobileSpeechTranscriptionLimits.method,
                params: ["locale": "zh-CN"],
                auth: nil
            )
        )
        guard case let .failure(error) = response else {
            Issue.record("expected invalid_params for a request without audio")
            return
        }
        #expect(error.code == "invalid_params")
        #expect(MobileHostService.mobileHostCapabilities(includingWorkspaceChanges: true)
            .contains(MobileSpeechTranscriptionLimits.capability))
    }
}

// MARK: - On-device recognition (integration)

/// Speaks a Mandarin sentence with `say`, converts it to 16 kHz mono WAV with
/// `afconvert`, and runs it through the real on-device recognizer. Skipped
/// where no Mandarin voice or no macOS 26 recognizer is available (CI).
struct MobileSpeechOnDeviceIntegrationTests {
    static var canRun: Bool {
        guard #available(macOS 26.0, *) else { return false }
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/say"),
              FileManager.default.isExecutableFile(atPath: "/usr/bin/afconvert") else { return false }
        return ProcessInfo.processInfo.environment["CMUX_SKIP_SPEECH_INTEGRATION"] == nil
    }

    @Test(.enabled(if: canRun), .timeLimit(.minutes(2)))
    func transcribesSpokenMandarinOnDevice() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("cmux-speech-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let aiff = directory.appendingPathComponent("speech.aiff")
        let wav = directory.appendingPathComponent("speech.wav")
        guard try run("/usr/bin/say", ["-v", "Tingting", "-o", aiff.path, "帮我跑一下单元测试"]) else {
            return // No Mandarin voice installed.
        }
        #expect(try run("/usr/bin/afconvert", ["-f", "WAVE", "-d", "LEI16@16000", "-c", "1", aiff.path, wav.path]))

        let service = MobileSpeechTranscriptionService(engine: MobileSystemSpeechTranscriber())
        let result = await service.transcribe(
            audioBase64: try Data(contentsOf: wav).base64EncodedString(),
            locale: "zh-CN",
            hints: nil
        )
        switch result {
        case let .success(transcript):
            #expect(transcript.localeIdentifier == "zh-CN")
            #expect(transcript.text.contains("测试"), "got \(transcript.text)")
        case let .failure(error) where error.code == "speech_model_downloading":
            return // First run on a fresh Mac: the model is still downloading.
        case let .failure(error):
            Issue.record("on-device transcription failed: \(error.code) \(error.message)")
        }
    }

    private func run(_ tool: String, _ arguments: [String]) throws -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus == 0
    }
}
