import Foundation

/// `mobile.speech.*` RPC handlers: on-device speech-to-text for paired
/// devices. Recognition lives in ``MobileSpeechTranscriptionService``; this
/// file only maps the wire params and result.
extension TerminalController {
    func v2MobileSpeechDispatch(
        method: String,
        params: [String: Any],
        service: MobileSpeechTranscriptionService = .shared
    ) async -> V2CallResult {
        switch method {
        case MobileSpeechTranscriptionLimits.method:
            return await v2MobileSpeechTranscribe(params: params, service: service)
        default:
            return .err(code: "method_not_found", message: "Unknown mobile method", data: [
                "method": method
            ])
        }
    }

    /// `mobile.speech.transcribe {audio_b64, locale?, hints?}` →
    /// `{text, locale, duration_ms, engine, processing_ms}`.
    ///
    /// Only Sendable values cross into the service actor; base64 and WAV
    /// decoding run there, off the main actor.
    func v2MobileSpeechTranscribe(
        params: [String: Any],
        service: MobileSpeechTranscriptionService = .shared
    ) async -> V2CallResult {
        let audioBase64 = params["audio_b64"] as? String
        let locale = params["locale"] as? String
        if params["locale"] != nil, !(params["locale"] is NSNull), locale == nil {
            return .err(code: "invalid_params", message: "locale must be a string", data: nil)
        }
        var hints: [String]?
        if let rawHints = params["hints"], !(rawHints is NSNull) {
            guard let strings = rawHints as? [String] else {
                return .err(code: "invalid_params", message: "hints must be an array of strings", data: nil)
            }
            hints = strings
        }
        switch await service.transcribe(audioBase64: audioBase64, locale: locale, hints: hints) {
        case let .success(transcript):
            return .ok(transcript.wirePayload)
        case let .failure(error):
            var data: [String: Any] = error.data
            data["retryable"] = error.isRetryable
            return .err(code: error.code, message: error.message, data: data)
        }
    }
}
