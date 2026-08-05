@preconcurrency import AVFoundation
import Foundation

/// Configuration for the direct DashScope network voice transports.
///
/// The API key is intentionally read from the process environment and kept in
/// memory only. CodexIsland never invokes the local `bl` client and never
/// persists this value.
public struct DashScopeVoiceConfiguration: Sendable {
    public let baseURL: URL
    public let apiKey: String
    public let ttsModel: String
    public let ttsVoice: String
    public let ttsFormat: String
    public let ttsSampleRate: Int
    public let asrModel: String
    public let asrSampleRate: Int
    public let asrLanguage: String
    public let asrRealtimeURL: URL
    public let asrUsesServerVAD: Bool
    public let asrVADThreshold: Double
    public let asrSilenceDurationMilliseconds: Int

    public init(environment: [String: String] = ProcessInfo.processInfo.environment) throws {
        guard let apiKey = environment["DASHSCOPE_API_KEY"], !apiKey.isEmpty else {
            throw VoiceTransportError.credentialMissing("DASHSCOPE_API_KEY")
        }

        let baseURLValue = environment["DASHSCOPE_BASE_URL"] ?? "https://dashscope.aliyuncs.com"
        guard let baseURL = URL(string: baseURLValue.trimmingCharacters(in: CharacterSet(charactersIn: "/"))) else {
            throw VoiceTransportError.network("DASHSCOPE_BASE_URL 不是有效 URL")
        }

        self.baseURL = baseURL
        self.apiKey = apiKey
        self.ttsModel = environment["DASHSCOPE_TTS_MODEL"] ?? "cosyvoice-v3-flash"
        self.ttsVoice = environment["DASHSCOPE_TTS_VOICE"] ?? "longxiaochun_v3"
        self.ttsFormat = environment["DASHSCOPE_TTS_FORMAT"] ?? "wav"
        self.ttsSampleRate = Int(environment["DASHSCOPE_TTS_SAMPLE_RATE"] ?? "24000") ?? 24_000
        self.asrModel = environment["DASHSCOPE_ASR_MODEL"] ?? "qwen3-asr-flash-realtime"
        self.asrSampleRate = Int(environment["DASHSCOPE_ASR_SAMPLE_RATE"] ?? "16000") ?? 16_000
        self.asrLanguage = environment["DASHSCOPE_ASR_LANGUAGE"] ?? "zh"

        let realtimeURLValue: String
        if let configuredURL = environment["DASHSCOPE_REALTIME_URL"], !configuredURL.isEmpty {
            realtimeURLValue = configuredURL
        } else if let workspaceID = environment["DASHSCOPE_WORKSPACE_ID"] ?? environment["BAILIAN_WORKSPACE_ID"],
                  !workspaceID.isEmpty {
            let region = environment["DASHSCOPE_REGION"] ?? "cn-beijing"
            realtimeURLValue = "wss://\(workspaceID).\(region).maas.aliyuncs.com/api-ws/v1/realtime"
        } else {
            // This is the public DashScope realtime endpoint. Regional
            // workspace endpoints can be supplied explicitly when required by
            // the account or region.
            realtimeURLValue = "wss://dashscope.aliyuncs.com/api-ws/v1/realtime"
        }
        guard let realtimeURL = URL(string: realtimeURLValue) else {
            throw VoiceTransportError.network("DASHSCOPE_REALTIME_URL 不是有效 URL")
        }
        self.asrRealtimeURL = realtimeURL

        let mode = (environment["DASHSCOPE_ASR_MODE"] ?? "server_vad").lowercased()
        self.asrUsesServerVAD = mode != "manual"
        self.asrVADThreshold = Double(environment["DASHSCOPE_ASR_VAD_THRESHOLD"] ?? "0.2") ?? 0.2
        self.asrSilenceDurationMilliseconds = Int(
            environment["DASHSCOPE_ASR_SILENCE_DURATION_MS"] ?? "400"
        ) ?? 400
    }

    public func endpoint(_ path: String, queryItems: [URLQueryItem] = []) -> URL {
        let path = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        var url = baseURL.appendingPathComponent(path)
        guard !queryItems.isEmpty,
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url
        }
        components.queryItems = queryItems
        url = components.url ?? url
        return url
    }

    public func realtimeEndpoint() -> URL {
        var components = URLComponents(url: asrRealtimeURL, resolvingAgainstBaseURL: false)
        var queryItems = components?.queryItems ?? []
        if !queryItems.contains(where: { $0.name == "model" }) {
            queryItems.append(URLQueryItem(name: "model", value: asrModel))
        }
        components?.queryItems = queryItems
        return components?.url ?? asrRealtimeURL
    }
}

@MainActor
private final class DashScopeHTTPClient {
    private var activeTasks: [UUID: URLSessionDataTask] = [:]

    func data(for request: URLRequest) async throws -> Data {
        let requestID = UUID()
        return try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { continuation in
                let task = URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
                    Task { @MainActor in
                        self?.activeTasks.removeValue(forKey: requestID)
                        if let error {
                            continuation.resume(throwing: error)
                            return
                        }
                        guard let httpResponse = response as? HTTPURLResponse,
                              let data else {
                            continuation.resume(throwing: VoiceTransportError.network("DashScope 返回了空响应"))
                            return
                        }
                        guard (200..<300).contains(httpResponse.statusCode) else {
                            let body = String(data: data, encoding: .utf8) ?? ""
                            let authorization = request.value(forHTTPHeaderField: "Authorization") ?? ""
                            continuation.resume(throwing: VoiceTransportError.network(
                                "DashScope HTTP \(httpResponse.statusCode): \(Self.redactedErrorBody(body, removing: authorization))"
                            ))
                            return
                        }
                        continuation.resume(returning: data)
                    }
                }
                activeTasks[requestID] = task
                task.resume()
            }
        }, onCancel: {
            Task { @MainActor [weak self] in
                self?.activeTasks.removeValue(forKey: requestID)?.cancel()
            }
        })
    }

    func cancelAll() {
        activeTasks.values.forEach { $0.cancel() }
        activeTasks.removeAll()
    }

    private static func redactedErrorBody(_ body: String, removing secret: String) -> String {
        let compact = body.replacingOccurrences(of: "\n", with: " ")
        guard !secret.isEmpty else { return String(compact.prefix(300)) }
        return String(compact.replacingOccurrences(of: secret, with: "<redacted>").prefix(300))
    }
}

@MainActor
public final class DashScopeTTSClient: VoiceOutputTransport {
    private let configuration: DashScopeVoiceConfiguration?
    private let configurationError: Error?
    private let http = DashScopeHTTPClient()
    private let playback = MacAudioPlayback()
    private var continuations: [UUID: AsyncStream<VoiceOutputEvent>.Continuation] = [:]

    public init(configuration: DashScopeVoiceConfiguration? = nil) {
        if let configuration {
            self.configuration = configuration
            self.configurationError = nil
        } else {
            do {
                self.configuration = try DashScopeVoiceConfiguration()
                self.configurationError = nil
            } catch {
                self.configuration = nil
                self.configurationError = error
            }
        }

        playback.onEvent = { [weak self] event in
            self?.emit(event)
        }
    }

    public func synthesizeAndPlay(text: String) async throws {
        guard let configuration else {
            throw configurationError ?? VoiceTransportError.credentialMissing("DASHSCOPE_API_KEY")
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        stopPlayback()
        var request = URLRequest(url: configuration.endpoint("/api/v1/services/audio/tts/SpeechSynthesizer"))
        request.httpMethod = "POST"
        request.setValue("Bearer \(configuration.apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": configuration.ttsModel,
            "input": [
                "text": trimmed,
                "voice": configuration.ttsVoice,
                "language_hints": [configuration.asrLanguage]
            ],
            "parameters": [
                "format": configuration.ttsFormat,
                "sample_rate": configuration.ttsSampleRate
            ]
        ])

        let responseData = try await http.data(for: request)
        let response = try Self.object(responseData)
        guard let output = response["output"] as? [String: Any],
              let audio = output["audio"] as? [String: Any] else {
            throw VoiceTransportError.network("DashScope TTS 响应缺少 output.audio")
        }

        let audioData: Data
        if let base64 = audio["data"] as? String, let decoded = Data(base64Encoded: base64) {
            audioData = decoded
        } else if let urlString = audio["url"] as? String, let url = URL(string: urlString) {
            audioData = try await http.data(for: URLRequest(url: url))
        } else {
            throw VoiceTransportError.network("DashScope TTS 响应没有可播放音频")
        }

        try playback.play(data: audioData)
    }

    public func stopPlayback() {
        http.cancelAll()
        playback.stop()
    }

    public func events() -> AsyncStream<VoiceOutputEvent> {
        AsyncStream { continuation in
            let id = UUID()
            continuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { @MainActor in
                    self?.continuations.removeValue(forKey: id)
                }
            }
        }
    }

    private func emit(_ event: VoiceOutputEvent) {
        continuations.values.forEach { $0.yield(event) }
    }

    private static func object(_ data: Data) throws -> [String: Any] {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw VoiceTransportError.network("DashScope 返回了无法解析的 JSON")
        }
        return object
    }
}

/// Direct DashScope Qwen3-ASR-Flash-Realtime WebSocket transport.
///
/// Audio is captured in memory, resampled to mono PCM16/16 kHz, base64 encoded
/// into `input_audio_buffer.append` events, and never written to a file. The
/// service provides high-frequency `text` + `stash` previews and a final
/// `transcript`. VAD is enabled by default; set `DASHSCOPE_ASR_MODE=manual` to
/// make release/commit control the sentence boundary.
@MainActor
public final class DashScopeRealtimeASRClient: VoiceInputTransport {
    private let configuration: DashScopeVoiceConfiguration?
    private let configurationError: Error?
    private let capture = MacMicrophoneCapture()
    private var continuations: [UUID: AsyncStream<VoiceInputEvent>.Continuation] = [:]
    private var socket: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var audioSendTail: Task<Void, Never>?
    private var sessionReadyContinuation: CheckedContinuation<Void, Error>?
    private var finishContinuation: CheckedContinuation<Void, Error>?
    private var isCapturing = false
    private var isFinishing = false
    private var hasFinished = false
    private var hasEmittedFinalTranscript = false
    private var hasEmittedStopped = false
    private var manualMode = false
    private var pcmEncoder = PCM16FrameEncoder(targetSampleRate: 16_000)

    public init(configuration: DashScopeVoiceConfiguration? = nil) {
        if let configuration {
            self.configuration = configuration
            self.configurationError = nil
        } else {
            do {
                self.configuration = try DashScopeVoiceConfiguration()
                self.configurationError = nil
            } catch {
                self.configuration = nil
                self.configurationError = error
            }
        }

        capture.onAudioFrame = { [weak self] data, format in
            self?.enqueueAudioFrame(data, format: format)
        }
    }

    deinit {
        receiveTask?.cancel()
        audioSendTail?.cancel()
        socket?.cancel(with: .goingAway, reason: nil)
    }

    public func startCapture(mode: VoiceCaptureMode) async throws {
        guard let configuration else {
            throw configurationError ?? VoiceTransportError.credentialMissing("DASHSCOPE_API_KEY")
        }

        cancelCapture()
        manualMode = !configuration.asrUsesServerVAD
        hasFinished = false
        hasEmittedFinalTranscript = false
        hasEmittedStopped = false
        isFinishing = false
        pcmEncoder = PCM16FrameEncoder(targetSampleRate: configuration.asrSampleRate)

        var request = URLRequest(url: configuration.realtimeEndpoint())
        request.setValue("Bearer \(configuration.apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("realtime=v1", forHTTPHeaderField: "OpenAI-Beta")

        let socket = URLSession.shared.webSocketTask(with: request)
        self.socket = socket
        socket.resume()
        receiveTask = Task { @MainActor [weak self] in
            await self?.receiveLoop(socket: socket)
        }

        do {
            try await configureSession(configuration: configuration)
        } catch {
            cancelCapture()
            throw error
        }
        do {
            try await capture.start()
            isCapturing = true
            emit(.voiceInputStarted)
        } catch {
            cancelCapture()
            throw error
        }
    }

    public func stopCapture() async throws {
        guard socket != nil else { return }
        capture.stop()
        isCapturing = false
        await audioSendTail?.value
        try await finishSession()
        emitStoppedIfNeeded()
    }

    public func cancelCapture() {
        capture.stop()
        isCapturing = false
        audioSendTail?.cancel()
        audioSendTail = nil
        receiveTask?.cancel()
        receiveTask = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        sessionReadyContinuation?.resume(throwing: VoiceTransportError.network("语音会话已取消"))
        sessionReadyContinuation = nil
        finishContinuation?.resume(throwing: VoiceTransportError.network("语音会话已取消"))
        finishContinuation = nil
        isFinishing = false
        hasFinished = false
        hasEmittedFinalTranscript = false
        hasEmittedStopped = false
    }

    public func events() -> AsyncStream<VoiceInputEvent> {
        AsyncStream { continuation in
            let id = UUID()
            continuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { @MainActor in
                    self?.continuations.removeValue(forKey: id)
                }
            }
        }
    }

    private func configureSession(configuration: DashScopeVoiceConfiguration) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            sessionReadyContinuation = continuation
            Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    var session: [String: Any] = [
                        "input_audio_format": "pcm",
                        "sample_rate": configuration.asrSampleRate,
                        "input_audio_transcription": [
                            "language": configuration.asrLanguage
                        ]
                    ]
                    if configuration.asrUsesServerVAD {
                        session["turn_detection"] = [
                            "type": "server_vad",
                            "threshold": configuration.asrVADThreshold,
                            "silence_duration_ms": configuration.asrSilenceDurationMilliseconds
                        ]
                    } else {
                        session["turn_detection"] = NSNull()
                    }
                    try await self.send([
                        "event_id": "event_\(UUID().uuidString)",
                        "type": "session.update",
                        "session": session
                    ])
                } catch {
                    self.resumeSessionReady(throwing: error)
                }
            }
        }
    }

    private func finishSession() async throws {
        if hasFinished { return }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            if hasFinished {
                continuation.resume()
                return
            }
            finishContinuation = continuation
            guard !isFinishing else { return }
            isFinishing = true
            Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    if self.manualMode {
                        try await self.send([
                            "event_id": "event_\(UUID().uuidString)",
                            "type": "input_audio_buffer.commit"
                        ])
                    }
                    try await self.send([
                        "event_id": "event_\(UUID().uuidString)",
                        "type": "session.finish"
                    ])
                } catch {
                    self.resumeFinish(throwing: error)
                }
            }
        }
    }

    private func enqueueAudioFrame(_ data: Data, format: AVAudioFormat) {
        guard isCapturing, socket != nil, let audio = pcmEncoder.encode(float32Data: data, sourceFormat: format) else {
            return
        }

        let previous = audioSendTail
        audioSendTail = Task { @MainActor [weak self] in
            await previous?.value
            guard let self, self.socket != nil, !Task.isCancelled else { return }
            do {
                try await self.send([
                    "event_id": "event_\(UUID().uuidString)",
                    "type": "input_audio_buffer.append",
                    "audio": audio.base64EncodedString()
                ])
            } catch {
                self.emit(.error(error.localizedDescription))
            }
        }
    }

    private func send(_ object: [String: Any]) async throws {
        guard let socket else {
            throw VoiceTransportError.network("DashScope 实时 ASR WebSocket 未连接")
        }
        let data = try JSONSerialization.data(withJSONObject: object)
        guard let text = String(data: data, encoding: .utf8) else {
            throw VoiceTransportError.network("无法编码 DashScope 实时 ASR 请求")
        }
        try await socket.send(.string(text))
    }

    private func receiveLoop(socket: URLSessionWebSocketTask) async {
        do {
            while !Task.isCancelled {
                let message = try await socket.receive()
                switch message {
                case let .string(text):
                    handleServerMessage(text)
                case let .data(data):
                    guard let text = String(data: data, encoding: .utf8) else {
                        throw VoiceTransportError.network("DashScope 实时 ASR 返回了无法解析的消息")
                    }
                    handleServerMessage(text)
                @unknown default:
                    break
                }
            }
        } catch {
            guard !Task.isCancelled, !hasFinished else { return }
            emit(.error(error.localizedDescription))
            resumeSessionReady(throwing: error)
            resumeFinish(throwing: error)
        }
    }

    private func handleServerMessage(_ text: String) {
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = object["type"] as? String else {
            emit(.error("DashScope 实时 ASR 返回了无法解析的 JSON"))
            return
        }

        switch type {
        case "session.created":
            break
        case "session.updated":
            resumeSessionReady()
        case "input_audio_buffer.speech_started":
            emit(.voiceInputStarted)
        case "input_audio_buffer.speech_stopped":
            emitStoppedIfNeeded()
        case "conversation.item.input_audio_transcription.text":
            let confirmed = object["text"] as? String ?? ""
            let stash = object["stash"] as? String ?? ""
            let preview = confirmed + stash
            if !preview.isEmpty {
                emit(.partialTranscript(preview))
            }
        case "conversation.item.input_audio_transcription.completed":
            let transcript = (object["transcript"] as? String ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !transcript.isEmpty, !hasEmittedFinalTranscript else { break }
            hasEmittedFinalTranscript = true
            capture.stop()
            isCapturing = false
            emit(.finalTranscript(transcript))
            beginAutomaticFinishIfNeeded()
        case "conversation.item.input_audio_transcription.failed":
            let error = object["error"] as? [String: Any]
            let message = error?["message"] as? String ?? "DashScope 实时 ASR 转写失败"
            emit(.error(message))
            resumeFinish(throwing: VoiceTransportError.network(message))
        case "session.finished":
            hasFinished = true
            emitStoppedIfNeeded()
            resumeFinish()
            socket?.cancel(with: .normalClosure, reason: nil)
            socket = nil
        case "error":
            let error = object["error"] as? [String: Any]
            let code = error?["code"] as? String
            let message = error?["message"] as? String ?? "DashScope 实时 ASR 服务错误"
            let detail = code.map { "\($0): \(message)" } ?? message
            let transportError = VoiceTransportError.network(detail)
            emit(.error(detail))
            resumeSessionReady(throwing: transportError)
            resumeFinish(throwing: transportError)
        default:
            break
        }
    }

    private func beginAutomaticFinishIfNeeded() {
        guard !isFinishing, !hasFinished, socket != nil else { return }
        isFinishing = true
        Task { @MainActor [weak self] in
            do {
                await self?.audioSendTail?.value
                try await self?.send([
                    "event_id": "event_\(UUID().uuidString)",
                    "type": "session.finish"
                ])
            } catch {
                self?.emit(.error(error.localizedDescription))
                self?.resumeFinish(throwing: error)
            }
        }
    }

    private func emit(_ event: VoiceInputEvent) {
        continuations.values.forEach { $0.yield(event) }
    }

    private func emitStoppedIfNeeded() {
        guard !hasEmittedStopped else { return }
        hasEmittedStopped = true
        emit(.voiceInputStopped)
    }

    private func resumeSessionReady(throwing error: Error? = nil) {
        guard let continuation = sessionReadyContinuation else { return }
        sessionReadyContinuation = nil
        if let error {
            continuation.resume(throwing: error)
        } else {
            continuation.resume()
        }
    }

    private func resumeFinish(throwing error: Error? = nil) {
        guard let continuation = finishContinuation else { return }
        finishContinuation = nil
        if let error {
            continuation.resume(throwing: error)
        } else {
            continuation.resume()
        }
    }
}

/// Compatibility name kept for existing callers. It now uses the verified
/// DashScope Qwen3-ASR realtime WebSocket transport, not a local client or
/// file-upload transcription path.
@MainActor
public final class AliyunRealtimeASRClient: VoiceInputTransport {
    private let client: DashScopeRealtimeASRClient

    public init(configuration: DashScopeVoiceConfiguration? = nil) {
        client = DashScopeRealtimeASRClient(configuration: configuration)
    }

    public func startCapture(mode: VoiceCaptureMode) async throws {
        try await client.startCapture(mode: mode)
    }

    public func stopCapture() async throws {
        try await client.stopCapture()
    }

    public func cancelCapture() {
        client.cancelCapture()
    }

    public func events() -> AsyncStream<VoiceInputEvent> {
        client.events()
    }
}

/// Compatibility name for the direct DashScope TTS provider boundary.
@MainActor
public final class AliyunTTSClient: VoiceOutputTransport {
    private let client: DashScopeTTSClient

    public init(configuration: DashScopeVoiceConfiguration? = nil) {
        client = DashScopeTTSClient(configuration: configuration)
    }

    public func synthesizeAndPlay(text: String) async throws {
        try await client.synthesizeAndPlay(text: text)
    }

    public func stopPlayback() {
        client.stopPlayback()
    }

    public func events() -> AsyncStream<VoiceOutputEvent> {
        client.events()
    }
}

@MainActor
private final class PCM16FrameEncoder {
    private let targetSampleRate: Int
    private var converter: AVAudioConverter?
    private var sourceFormat: AVAudioFormat?

    init(targetSampleRate: Int) {
        self.targetSampleRate = targetSampleRate
    }

    func encode(float32Data: Data, sourceFormat format: AVAudioFormat) -> Data? {
        let frameCount = float32Data.count / MemoryLayout<Float>.size
        guard frameCount > 0, format.sampleRate > 0 else { return nil }

        let monoFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: format.sampleRate,
            channels: 1,
            interleaved: false
        )
        guard let monoFormat,
              let inputBuffer = AVAudioPCMBuffer(
                pcmFormat: monoFormat,
                frameCapacity: AVAudioFrameCount(frameCount)
              ) else { return nil }
        inputBuffer.frameLength = AVAudioFrameCount(frameCount)
        float32Data.withUnsafeBytes { rawBuffer in
            guard let source = rawBuffer.baseAddress,
                  let destination = inputBuffer.floatChannelData?[0] else { return }
            destination.update(from: source.assumingMemoryBound(to: Float.self), count: frameCount)
        }

        let outputBuffer: AVAudioPCMBuffer
        if abs(format.sampleRate - Double(targetSampleRate)) < 0.5 {
            outputBuffer = inputBuffer
        } else {
            let needsNewConverter = sourceFormat == nil
                || abs(sourceFormat?.sampleRate ?? 0 - format.sampleRate) > 0.5
            if needsNewConverter {
                sourceFormat = monoFormat
                let outputFormat = AVAudioFormat(
                    commonFormat: .pcmFormatFloat32,
                    sampleRate: Double(targetSampleRate),
                    channels: 1,
                    interleaved: false
                )
                guard let outputFormat,
                      let converter = AVAudioConverter(from: monoFormat, to: outputFormat) else {
                    return nil
                }
                self.converter = converter
            }

            guard let converter = self.converter else { return nil }
            let outputFormat = converter.outputFormat
            guard let converted = AVAudioPCMBuffer(
                    pcmFormat: outputFormat,
                    frameCapacity: AVAudioFrameCount(
                        ceil(Double(frameCount) * Double(targetSampleRate) / format.sampleRate) + 8
                    )
                  ) else { return nil }

            var supplied = false
            var conversionError: NSError?
            let status = converter.convert(to: converted, error: &conversionError) { _, inputStatus in
                if supplied {
                    inputStatus.pointee = .endOfStream
                    return nil
                }
                supplied = true
                inputStatus.pointee = .haveData
                return inputBuffer
            }
            guard status != .error, conversionError == nil, converted.frameLength > 0 else { return nil }
            outputBuffer = converted
        }

        guard let floatChannel = outputBuffer.floatChannelData?[0] else { return nil }
        let sampleCount = Int(outputBuffer.frameLength)
        var pcm = Data(capacity: sampleCount * MemoryLayout<Int16>.size)
        for index in 0..<sampleCount {
            let clamped = max(-1, min(1, floatChannel[index]))
            var sample = Int16(clamped * Float(Int16.max)).littleEndian
            pcm.append(Data(bytes: &sample, count: MemoryLayout<Int16>.size))
        }
        return pcm
    }
}
