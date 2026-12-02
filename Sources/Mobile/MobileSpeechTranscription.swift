import AVFAudio
import Foundation
import Speech

// MARK: - Wire contract

/// `mobile.speech.transcribe`: on-device speech-to-text for paired devices
/// (Fleet's third-party device clients, such as an e-ink handheld, that can
/// record audio but cannot run a recognizer themselves).
///
/// Request params:
/// - `audio_b64` (required): base64 of a RIFF/WAVE file holding 16-bit PCM,
///   mono (stereo is downmixed), 8–48 kHz. 16 kHz mono is the expected input.
/// - `locale` (optional): BCP-47 identifier, default `zh-CN`.
/// - `hints` (optional): up to ``MobileSpeechTranscriptionLimits/maximumHintCount``
///   phrases (code terms, names) to bias recognition.
///
/// Result: `{text, locale, duration_ms, engine, processing_ms}`.
///
/// Recognition never leaves the Mac: macOS 26+ uses `SpeechAnalyzer` +
/// `SpeechTranscriber` (no Speech Recognition permission needed); older macOS
/// falls back to `SFSpeechRecognizer` with `requiresOnDeviceRecognition`.
/// See docs/fleet-device-speech-and-remote-access.md.
enum MobileSpeechTranscriptionLimits {
    static let method = "mobile.speech.transcribe"
    static let capability = "speech.transcribe.v1"
    static let defaultLocaleIdentifier = "zh-CN"
    /// Longest accepted clip. A small tolerance absorbs recorders that stop a
    /// few frames late.
    static let maximumDurationSeconds: Double = 60
    static let durationToleranceSeconds: Double = 0.5
    static let minimumDurationSeconds: Double = 0.1
    static let minimumSampleRate: Double = 8_000
    static let maximumSampleRate: Double = 48_000
    /// 60.5 s of 48 kHz stereo 16-bit PCM plus header, base64-expanded, rounded
    /// up. Well under the 8 MiB frame cap.
    static let maximumBase64Length = 8_000_000
    static let maximumHintCount = 64
    static let maximumHintLength = 64
    /// How long one request waits for a missing on-device model to download
    /// before answering `speech_model_downloading` (the download continues).
    static let assetInstallWaitSeconds: Double = 20
    /// Upper bound on one recognition pass.
    static let recognitionTimeoutSeconds: Double = 60
    /// How long the legacy engine waits for the user to answer the Speech
    /// Recognition permission prompt on the Mac.
    static let authorizationWaitSeconds: Double = 30
}

/// A failure with a stable wire `code`. Messages are diagnostics for
/// developers; device UIs should key off `code`.
struct MobileSpeechTranscriptionError: Error, Equatable, Sendable {
    let code: String
    let message: String
    let data: [String: String]

    init(_ code: String, _ message: String, data: [String: String] = [:]) {
        self.code = code
        self.message = message
        self.data = data
    }

    static func invalidParams(_ message: String) -> Self { .init("invalid_params", message) }
    static func invalidAudio(_ message: String) -> Self { .init("invalid_audio", message) }

    /// Codes a client may retry unchanged after a short delay.
    var isRetryable: Bool {
        ["busy", "speech_model_downloading", "transcription_timeout", "speech_unavailable"].contains(code)
    }
}

// MARK: - Audio

/// Decoded mono 16-bit PCM.
struct MobileSpeechPCMAudio: Sendable, Equatable {
    let sampleRate: Double
    let samples: [Int16]

    var durationSeconds: Double { Double(samples.count) / sampleRate }
    var durationMilliseconds: Int { Int((durationSeconds * 1000).rounded()) }
}

enum MobileSpeechWAVDecoder {
    private static let pcmFormatTag: UInt16 = 1
    private static let extensibleFormatTag: UInt16 = 0xFFFE

    /// Decodes a RIFF/WAVE file holding 16-bit integer PCM. Accepts the
    /// `WAVE_FORMAT_EXTENSIBLE` header, 1 or 2 channels (stereo is averaged to
    /// mono), and a `data` chunk whose declared size is 0, 0xFFFFFFFF, or past
    /// the end of the buffer (streaming recorders cannot patch the header).
    static func decode(_ data: Data) throws -> MobileSpeechPCMAudio {
        let bytes = [UInt8](data)
        guard bytes.count >= 12,
              bytes[0..<4].elementsEqual("RIFF".utf8),
              bytes[8..<12].elementsEqual("WAVE".utf8) else {
            throw MobileSpeechTranscriptionError.invalidAudio("audio_b64 is not a RIFF/WAVE file")
        }

        var format: (tag: UInt16, channels: Int, sampleRate: Double, bits: Int, blockAlign: Int)?
        var offset = 12
        while offset + 8 <= bytes.count {
            let chunkID = String(decoding: bytes[offset..<offset + 4], as: UTF8.self)
            let declared = Int(readUInt32(bytes, offset + 4))
            let bodyStart = offset + 8
            let available = bytes.count - bodyStart
            switch chunkID {
            case "fmt ":
                guard declared >= 16, available >= 16 else {
                    throw MobileSpeechTranscriptionError.invalidAudio("WAV fmt chunk is truncated")
                }
                var tag = readUInt16(bytes, bodyStart)
                if tag == extensibleFormatTag, declared >= 40, available >= 40 {
                    // SubFormat GUID begins with the real format tag.
                    tag = readUInt16(bytes, bodyStart + 24)
                }
                format = (
                    tag: tag,
                    channels: Int(readUInt16(bytes, bodyStart + 2)),
                    sampleRate: Double(readUInt32(bytes, bodyStart + 4)),
                    bits: Int(readUInt16(bytes, bodyStart + 14)),
                    blockAlign: Int(readUInt16(bytes, bodyStart + 12))
                )
            case "data":
                guard let format else {
                    throw MobileSpeechTranscriptionError.invalidAudio("WAV data chunk precedes its fmt chunk")
                }
                let length = (declared == 0 || declared > available) ? available : declared
                return try decodeSamples(bytes, start: bodyStart, length: length, format: format)
            default:
                break
            }
            guard declared <= available else { break }
            offset = bodyStart + declared + (declared & 1)
        }
        throw MobileSpeechTranscriptionError.invalidAudio("WAV file has no data chunk")
    }

    private static func decodeSamples(
        _ bytes: [UInt8],
        start: Int,
        length: Int,
        format: (tag: UInt16, channels: Int, sampleRate: Double, bits: Int, blockAlign: Int)
    ) throws -> MobileSpeechPCMAudio {
        guard format.tag == pcmFormatTag, format.bits == 16 else {
            throw MobileSpeechTranscriptionError.invalidAudio(
                "WAV must be 16-bit integer PCM (got format \(format.tag), \(format.bits) bits)"
            )
        }
        guard format.channels == 1 || format.channels == 2 else {
            throw MobileSpeechTranscriptionError.invalidAudio("WAV must be mono or stereo (got \(format.channels) channels)")
        }
        let limits = MobileSpeechTranscriptionLimits.self
        guard format.sampleRate >= limits.minimumSampleRate, format.sampleRate <= limits.maximumSampleRate else {
            throw MobileSpeechTranscriptionError.invalidAudio(
                "WAV sample rate must be 8000–48000 Hz (got \(Int(format.sampleRate)))"
            )
        }
        let frameBytes = 2 * format.channels
        let frameCount = length / frameBytes
        var samples = [Int16]()
        samples.reserveCapacity(frameCount)
        for frame in 0..<frameCount {
            let base = start + frame * frameBytes
            if format.channels == 1 {
                samples.append(Int16(bitPattern: readUInt16(bytes, base)))
            } else {
                let left = Int32(Int16(bitPattern: readUInt16(bytes, base)))
                let right = Int32(Int16(bitPattern: readUInt16(bytes, base + 2)))
                samples.append(Int16((left + right) / 2))
            }
        }
        return MobileSpeechPCMAudio(sampleRate: format.sampleRate, samples: samples)
    }

    private static func readUInt16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
        UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8
    }

    private static func readUInt32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(bytes[offset])
            | UInt32(bytes[offset + 1]) << 8
            | UInt32(bytes[offset + 2]) << 16
            | UInt32(bytes[offset + 3]) << 24
    }
}

extension MobileSpeechPCMAudio {
    /// The samples as an `AVAudioPCMBuffer` in `format`, resampling and
    /// converting sample type when needed.
    func pcmBuffer(convertedTo format: AVAudioFormat?) throws -> AVAudioPCMBuffer {
        guard let sourceFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: sampleRate,
            channels: 1,
            interleaved: true
        ), let source = AVAudioPCMBuffer(
            pcmFormat: sourceFormat,
            frameCapacity: AVAudioFrameCount(max(samples.count, 1))
        ), let channel = source.int16ChannelData?[0] else {
            throw MobileSpeechTranscriptionError("transcription_failed", "could not allocate an audio buffer")
        }
        samples.withUnsafeBufferPointer { pointer in
            if let base = pointer.baseAddress {
                channel.update(from: base, count: samples.count)
            }
        }
        source.frameLength = AVAudioFrameCount(samples.count)
        guard let format, format != sourceFormat else { return source }

        guard let converter = AVAudioConverter(from: sourceFormat, to: format) else {
            throw MobileSpeechTranscriptionError("transcription_failed", "no audio converter to \(format)")
        }
        let ratio = format.sampleRate / sourceFormat.sampleRate
        let capacity = AVAudioFrameCount(Double(samples.count) * ratio) + 4096
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else {
            throw MobileSpeechTranscriptionError("transcription_failed", "could not allocate a converted audio buffer")
        }
        var delivered = false
        var conversionError: NSError?
        let status = converter.convert(to: output, error: &conversionError) { _, inputStatus in
            if delivered {
                inputStatus.pointee = .endOfStream
                return nil
            }
            delivered = true
            inputStatus.pointee = .haveData
            return source
        }
        if status == .error {
            throw MobileSpeechTranscriptionError(
                "transcription_failed",
                "audio conversion failed: \(conversionError?.localizedDescription ?? "unknown error")"
            )
        }
        return output
    }
}

// MARK: - Request parsing

struct MobileSpeechTranscriptionRequest: Sendable, Equatable {
    let audio: MobileSpeechPCMAudio
    let localeIdentifier: String
    let hints: [String]

    /// Validates the wire params. `audioBase64` is the raw `audio_b64` value
    /// (`nil` when absent or not a string). Standard and URL-safe base64 are
    /// accepted, with or without padding; whitespace and line breaks are
    /// ignored.
    static func parse(
        audioBase64: String?,
        locale: String?,
        hints: [String]?
    ) throws -> Self {
        guard let audioBase64, !audioBase64.isEmpty else {
            throw MobileSpeechTranscriptionError.invalidParams("audio_b64 (base64 WAV) is required")
        }
        let limits = MobileSpeechTranscriptionLimits.self
        guard audioBase64.utf8.count <= limits.maximumBase64Length else {
            throw MobileSpeechTranscriptionError(
                "audio_too_large",
                "audio_b64 exceeds \(limits.maximumBase64Length) characters",
                data: ["max_base64_length": String(limits.maximumBase64Length)]
            )
        }
        guard let wav = decodeBase64(audioBase64) else {
            throw MobileSpeechTranscriptionError.invalidParams("audio_b64 is not valid base64")
        }
        let audio = try MobileSpeechWAVDecoder.decode(wav)
        let maximumMilliseconds = String(Int(limits.maximumDurationSeconds * 1000))
        guard audio.durationSeconds <= limits.maximumDurationSeconds + limits.durationToleranceSeconds else {
            throw MobileSpeechTranscriptionError(
                "audio_too_long",
                "audio is \(audio.durationMilliseconds) ms; the limit is \(maximumMilliseconds) ms",
                data: ["max_duration_ms": maximumMilliseconds, "duration_ms": String(audio.durationMilliseconds)]
            )
        }
        guard audio.durationSeconds >= limits.minimumDurationSeconds else {
            throw MobileSpeechTranscriptionError(
                "audio_too_short",
                "audio is \(audio.durationMilliseconds) ms; at least \(Int(limits.minimumDurationSeconds * 1000)) ms is required",
                data: ["duration_ms": String(audio.durationMilliseconds)]
            )
        }
        return Self(
            audio: audio,
            localeIdentifier: try normalizedLocale(locale),
            hints: try normalizedHints(hints)
        )
    }

    static func normalizedLocale(_ raw: String?) throws -> String {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty else { return MobileSpeechTranscriptionLimits.defaultLocaleIdentifier }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")
        guard trimmed.count <= 35, trimmed.unicodeScalars.allSatisfy(allowed.contains) else {
            throw MobileSpeechTranscriptionError.invalidParams("locale must be a BCP-47 identifier such as zh-CN")
        }
        return trimmed.replacingOccurrences(of: "_", with: "-")
    }

    static func normalizedHints(_ raw: [String]?) throws -> [String] {
        guard let raw else { return [] }
        let limits = MobileSpeechTranscriptionLimits.self
        let hints = raw
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard hints.count <= limits.maximumHintCount,
              hints.allSatisfy({ $0.count <= limits.maximumHintLength }) else {
            throw MobileSpeechTranscriptionError.invalidParams(
                "hints allows at most \(limits.maximumHintCount) phrases of \(limits.maximumHintLength) characters"
            )
        }
        return hints
    }

    private static func decodeBase64(_ raw: String) -> Data? {
        var normalized = String(raw.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) })
        normalized = normalized
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = normalized.utf8.count % 4
        if remainder == 1 { return nil }
        if remainder > 0 {
            normalized += String(repeating: "=", count: 4 - remainder)
        }
        return Data(base64Encoded: normalized)
    }
}

// MARK: - Engine

struct MobileSpeechEngineOutput: Sendable, Equatable {
    let text: String
    /// The locale the recognizer actually used, as BCP-47.
    let localeIdentifier: String
    /// `speech_analyzer` (macOS 26+) or `sf_speech_recognizer` (on-device fallback).
    let engine: String
}

protocol MobileSpeechTranscribing: Sendable {
    func transcribe(
        audio: MobileSpeechPCMAudio,
        localeIdentifier: String,
        hints: [String]
    ) async throws -> MobileSpeechEngineOutput
}

/// The production engine: Apple's on-device recognizers, newest first.
struct MobileSystemSpeechTranscriber: MobileSpeechTranscribing {
    func transcribe(
        audio: MobileSpeechPCMAudio,
        localeIdentifier: String,
        hints: [String]
    ) async throws -> MobileSpeechEngineOutput {
        if #available(macOS 26.0, *), SpeechTranscriber.isAvailable {
            return try await MobileSpeechAnalyzerEngine.transcribe(
                audio: audio,
                localeIdentifier: localeIdentifier,
                hints: hints
            )
        }
        return try await MobileLegacySpeechRecognizerEngine.transcribe(
            audio: audio,
            localeIdentifier: localeIdentifier,
            hints: hints
        )
    }
}

/// Joins recognizer segments and tidies the spacing recognizers leave around
/// CJK punctuation (`一下 ，然后` becomes `一下，然后`).
enum MobileSpeechTranscriptText {
    static func normalize(_ segments: [String]) -> String {
        var text = segments.joined()
        text = text.replacingOccurrences(of: #"[ \t]+"#, with: " ", options: .regularExpression)
        text = text.replacingOccurrences(
            of: #"\s+([，。！？、；：」』）])"#,
            with: "$1",
            options: .regularExpression
        )
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

@available(macOS 26.0, *)
enum MobileSpeechAnalyzerEngine {
    static func transcribe(
        audio: MobileSpeechPCMAudio,
        localeIdentifier: String,
        hints: [String]
    ) async throws -> MobileSpeechEngineOutput {
        let requested = Locale(identifier: localeIdentifier)
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: requested) else {
            let supported = await SpeechTranscriber.supportedLocales
                .map { $0.identifier(.bcp47) }
                .sorted()
            throw MobileSpeechTranscriptionError(
                "unsupported_locale",
                "on-device speech recognition does not support \(localeIdentifier)",
                data: ["supported_locales": supported.joined(separator: ",")]
            )
        }
        let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
        try await MobileSpeechAssetInstaller.shared.ensureInstalled(
            transcriber: transcriber,
            localeIdentifier: locale.identifier(.bcp47)
        )

        let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber])
        let buffer = try audio.pcmBuffer(convertedTo: format)
        let analyzer = SpeechAnalyzer(
            modules: [transcriber],
            options: SpeechAnalyzer.Options(priority: .userInitiated, modelRetention: .lingering)
        )
        if !hints.isEmpty {
            let context = AnalysisContext()
            context.contextualStrings[.general] = hints
            try await analyzer.setContext(context)
        }

        let collector = Task { () throws -> [String] in
            var segments: [String] = []
            for try await result in transcriber.results {
                segments.append(String(result.text.characters))
            }
            return segments
        }
        let (input, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        continuation.yield(AnalyzerInput(buffer: buffer))
        continuation.finish()
        do {
            if let end = try await analyzer.analyzeSequence(input) {
                try await analyzer.finalizeAndFinish(through: end)
            } else {
                await analyzer.cancelAndFinishNow()
            }
        } catch {
            collector.cancel()
            await analyzer.cancelAndFinishNow()
            throw MobileSpeechTranscriptionError(
                "transcription_failed",
                "speech analysis failed: \(error.localizedDescription)"
            )
        }
        let segments = try await collector.value
        return MobileSpeechEngineOutput(
            text: MobileSpeechTranscriptText.normalize(segments),
            localeIdentifier: locale.identifier(.bcp47),
            engine: "speech_analyzer"
        )
    }
}

/// Downloads missing on-device speech models once per locale and lets each
/// request wait a bounded time for them.
@available(macOS 26.0, *)
actor MobileSpeechAssetInstaller {
    static let shared = MobileSpeechAssetInstaller()

    private var installs: [String: Task<Void, Error>] = [:]

    func ensureInstalled(transcriber: SpeechTranscriber, localeIdentifier: String) async throws {
        switch await AssetInventory.status(forModules: [transcriber]) {
        case .installed:
            return
        case .unsupported:
            throw MobileSpeechTranscriptionError(
                "unsupported_locale",
                "this Mac cannot install the on-device speech model for \(localeIdentifier)"
            )
        case .supported, .downloading:
            break
        @unknown default:
            break
        }

        let install: Task<Void, Error>
        if let existing = installs[localeIdentifier] {
            install = existing
        } else {
            let request: AssetInstallationRequest?
            do {
                // Reserves the locale for this app and returns nil when the
                // model is already on disk.
                request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber])
            } catch {
                throw MobileSpeechTranscriptionError(
                    "speech_unavailable",
                    "could not reserve the on-device speech model for \(localeIdentifier): \(error.localizedDescription)"
                )
            }
            guard let request else { return }
            install = Task { try await request.downloadAndInstall() }
            installs[localeIdentifier] = install
        }

        let deadline = Date().addingTimeInterval(MobileSpeechTranscriptionLimits.assetInstallWaitSeconds)
        while Date() < deadline {
            if await AssetInventory.status(forModules: [transcriber]) == .installed {
                installs[localeIdentifier] = nil
                return
            }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        throw MobileSpeechTranscriptionError(
            "speech_model_downloading",
            "the on-device speech model for \(localeIdentifier) is downloading; retry shortly",
            data: ["locale": localeIdentifier]
        )
    }
}

/// macOS 14/15 fallback. Unlike `SpeechAnalyzer`, it needs the Speech
/// Recognition permission; the first request prompts on the Mac.
enum MobileLegacySpeechRecognizerEngine {
    static func transcribe(
        audio: MobileSpeechPCMAudio,
        localeIdentifier: String,
        hints: [String]
    ) async throws -> MobileSpeechEngineOutput {
        try await ensureAuthorized()
        let locale = Locale(identifier: localeIdentifier)
        guard let recognizer = SFSpeechRecognizer(locale: locale) else {
            throw MobileSpeechTranscriptionError(
                "unsupported_locale",
                "speech recognition does not support \(localeIdentifier)",
                data: ["supported_locales": SFSpeechRecognizer.supportedLocales()
                    .map { $0.identifier(.bcp47) }
                    .sorted()
                    .joined(separator: ",")]
            )
        }
        guard recognizer.supportsOnDeviceRecognition else {
            throw MobileSpeechTranscriptionError(
                "unsupported_locale",
                "on-device recognition is not available for \(localeIdentifier) on this Mac"
            )
        }
        guard recognizer.isAvailable else {
            throw MobileSpeechTranscriptionError("speech_unavailable", "the speech recognizer is temporarily unavailable")
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        request.addsPunctuation = true
        request.contextualStrings = hints
        request.append(try audio.pcmBuffer(convertedTo: request.nativeAudioFormat))
        request.endAudio()

        let text: String = try await withCheckedThrowingContinuation { continuation in
            let once = MobileSpeechResumeOnce()
            // The handler captures the recognizer so it outlives this scope
            // until recognition reports a final result or an error.
            _ = recognizer.recognitionTask(with: request) { [recognizer] result, error in
                _ = recognizer
                if let result, result.isFinal {
                    once.run { continuation.resume(returning: result.bestTranscription.formattedString) }
                } else if let error {
                    once.run {
                        continuation.resume(throwing: MobileSpeechTranscriptionError(
                            "transcription_failed",
                            "speech recognition failed: \(error.localizedDescription)"
                        ))
                    }
                }
            }
        }
        return MobileSpeechEngineOutput(
            text: MobileSpeechTranscriptText.normalize([text]),
            localeIdentifier: recognizer.locale.identifier(.bcp47),
            engine: "sf_speech_recognizer"
        )
    }

    private static func ensureAuthorized() async throws {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized:
            return
        case .denied, .restricted:
            throw permissionDenied()
        case .notDetermined:
            break
        @unknown default:
            break
        }
        let status: SFSpeechRecognizerAuthorizationStatus? = await withCheckedContinuation { continuation in
            let once = MobileSpeechResumeOnce()
            SFSpeechRecognizer.requestAuthorization { status in
                once.run { continuation.resume(returning: status) }
            }
            DispatchQueue.global().asyncAfter(
                deadline: .now() + MobileSpeechTranscriptionLimits.authorizationWaitSeconds
            ) {
                once.run { continuation.resume(returning: nil) }
            }
        }
        switch status {
        case .authorized?:
            return
        case nil, .notDetermined?:
            throw MobileSpeechTranscriptionError(
                "speech_permission_required",
                "allow Speech Recognition for Fleet on the Mac (System Settings > Privacy & Security > Speech Recognition), then retry"
            )
        default:
            throw permissionDenied()
        }
    }

    private static func permissionDenied() -> MobileSpeechTranscriptionError {
        MobileSpeechTranscriptionError(
            "speech_permission_denied",
            "Speech Recognition is turned off for Fleet (System Settings > Privacy & Security > Speech Recognition)"
        )
    }
}

/// Resumes a continuation at most once across racing callbacks.
private final class MobileSpeechResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func run(_ body: () -> Void) {
        lock.lock()
        let shouldRun = !done
        done = true
        lock.unlock()
        if shouldRun { body() }
    }
}

// MARK: - Service

struct MobileSpeechTranscript: Sendable, Equatable {
    let text: String
    let localeIdentifier: String
    let durationMilliseconds: Int
    let engine: String
    let processingMilliseconds: Int

    var wirePayload: [String: Any] {
        [
            "text": text,
            "locale": localeIdentifier,
            "duration_ms": durationMilliseconds,
            "engine": engine,
            "processing_ms": processingMilliseconds,
        ]
    }
}

/// Validates requests, runs one recognition at a time, and bounds each run.
actor MobileSpeechTranscriptionService {
    static let shared = MobileSpeechTranscriptionService(engine: MobileSystemSpeechTranscriber())

    private let engine: any MobileSpeechTranscribing
    private let timeoutSeconds: Double
    private var inFlight = false

    init(
        engine: any MobileSpeechTranscribing,
        timeoutSeconds: Double = MobileSpeechTranscriptionLimits.recognitionTimeoutSeconds
    ) {
        self.engine = engine
        self.timeoutSeconds = timeoutSeconds
    }

    func transcribe(
        audioBase64: String?,
        locale: String?,
        hints: [String]?
    ) async -> Result<MobileSpeechTranscript, MobileSpeechTranscriptionError> {
        guard !inFlight else {
            return .failure(.init("busy", "another transcription is running; retry shortly"))
        }
        inFlight = true
        defer { inFlight = false }

        let started = Date()
        let request: MobileSpeechTranscriptionRequest
        do {
            request = try MobileSpeechTranscriptionRequest.parse(audioBase64: audioBase64, locale: locale, hints: hints)
        } catch {
            return .failure(Self.wireError(error))
        }

        let engine = engine
        let timeoutSeconds = timeoutSeconds
        do {
            // Race recognition against a deadline without waiting for an
            // engine that ignores cancellation (a task group would).
            let output: MobileSpeechEngineOutput = try await withCheckedThrowingContinuation { continuation in
                let once = MobileSpeechResumeOnce()
                let work = Task {
                    do {
                        let output = try await engine.transcribe(
                            audio: request.audio,
                            localeIdentifier: request.localeIdentifier,
                            hints: request.hints
                        )
                        once.run { continuation.resume(returning: output) }
                    } catch {
                        once.run { continuation.resume(throwing: error) }
                    }
                }
                Task {
                    try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                    once.run {
                        work.cancel()
                        continuation.resume(throwing: MobileSpeechTranscriptionError(
                            "transcription_timeout",
                            "recognition did not finish within \(Int(timeoutSeconds)) s"
                        ))
                    }
                }
            }
            return .success(MobileSpeechTranscript(
                text: output.text,
                localeIdentifier: output.localeIdentifier,
                durationMilliseconds: request.audio.durationMilliseconds,
                engine: output.engine,
                processingMilliseconds: Int((Date().timeIntervalSince(started) * 1000).rounded())
            ))
        } catch {
            return .failure(Self.wireError(error))
        }
    }

    private static func wireError(_ error: Error) -> MobileSpeechTranscriptionError {
        if let error = error as? MobileSpeechTranscriptionError { return error }
        return .init("transcription_failed", error.localizedDescription)
    }
}
