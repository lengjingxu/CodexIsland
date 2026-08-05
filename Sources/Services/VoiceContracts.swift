import AVFoundation
import Foundation
import Security

public enum VoiceCaptureMode: String, Codable, CaseIterable, Sendable {
    case pushToTalk
    case handsFree
}

public enum VoiceSessionState: String, Codable, Sendable {
    case idle
    case armed
    case listening
    case transcribing
    case sending
    case agentSpeaking
    case interrupted
    case error
}

public enum VoiceInputEvent: Equatable, Sendable {
    case voiceInputStarted
    case partialTranscript(String)
    case finalTranscript(String)
    case voiceInputStopped
    case error(String)
}

public enum VoiceOutputEvent: Equatable, Sendable {
    case voiceOutputStarted
    case voiceOutputStopped
    case voiceOutputFinished
    case error(String)
}

public enum TalkHeadEvent: Equatable, Sendable {
    case voiceInputStarted
    case voiceInputPartial(String)
    case voiceInputCompleted(String)
    case voiceOutputStarted
    case voiceOutputStopped
    case agentMessageDelta(String)
    case agentMessageCompleted(String)
    case avatarStateChanged(String)
}

public enum VoiceTransportError: LocalizedError, Equatable {
    case microphonePermissionDenied
    case microphoneUnavailable
    case audioFormatInvalid
    case providerContractNotVerified(String)
    case credentialMissing(String)
    case playbackFailed(String)

    public var errorDescription: String? {
        switch self {
        case .microphonePermissionDenied:
            return "没有麦克风权限，请在系统设置中允许 CodexIsland 使用麦克风。"
        case .microphoneUnavailable:
            return "当前没有可用的麦克风设备。"
        case .audioFormatInvalid:
            return "麦克风音频格式不受支持。"
        case let .providerContractNotVerified(provider):
            return "尚未验证 \(provider) 的实时语音契约，当前不会发送或伪造语音请求。"
        case let .credentialMissing(account):
            return "Keychain 中没有找到语音服务凭据：\(account)"
        case let .playbackFailed(message):
            return "语音播放失败：\(message)"
        }
    }
}

@MainActor
public protocol VoiceInputTransport: AnyObject {
    func startCapture(mode: VoiceCaptureMode) async throws
    func stopCapture() async throws
    func events() -> AsyncStream<VoiceInputEvent>
}

@MainActor
public protocol VoiceOutputTransport: AnyObject {
    func synthesizeAndPlay(text: String) async throws
    func stopPlayback()
    func events() -> AsyncStream<VoiceOutputEvent>
}

/// The local voice event bus is the only dependency a future TalkHead needs.
@MainActor
public final class TalkHeadEventHub {
    public static let shared = TalkHeadEventHub()

    private var continuations: [UUID: AsyncStream<TalkHeadEvent>.Continuation] = [:]

    private init() {}

    public func events() -> AsyncStream<TalkHeadEvent> {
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

    public func emit(_ event: TalkHeadEvent) {
        continuations.values.forEach { $0.yield(event) }
    }
}

public enum KeychainSecretStore {
    public static func save(_ secret: String, service: String, account: String) throws {
        let data = Data(secret.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let attributes: [String: Any] = [kSecValueData as String: data]
        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecItemNotFound {
            var insert = query
            insert[kSecValueData as String] = data
            let status = SecItemAdd(insert as CFDictionary, nil)
            guard status == errSecSuccess else { throw KeychainError.status(status) }
        } else if updateStatus != errSecSuccess {
            throw KeychainError.status(updateStatus)
        }
    }

    public static func read(service: String, account: String) throws -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess,
              let data = result as? Data,
              let secret = String(data: data, encoding: .utf8) else {
            throw KeychainError.status(status)
        }
        return secret
    }

    public enum KeychainError: LocalizedError, Equatable {
        case status(OSStatus)

        public var errorDescription: String? {
            "Keychain 操作失败 (OSStatus \(statusCode))"
        }

        private var statusCode: OSStatus {
            switch self {
            case let .status(value): return value
            }
        }
    }
}

/// Native microphone capture. It forwards audio frames in memory only; it
/// never writes raw recordings to disk.
@MainActor
public final class MacMicrophoneCapture {
    public var onAudioFrame: ((Data, AVAudioFormat) -> Void)?

    private let engine = AVAudioEngine()
    private var isCapturing = false

    public init() {}

    public func start() async throws {
        guard !isCapturing else { return }
        guard AVCaptureDevice.default(for: .audio) != nil else {
            throw VoiceTransportError.microphoneUnavailable
        }

        let permission = AVCaptureDevice.authorizationStatus(for: .audio)
        if permission == .denied || permission == .restricted {
            throw VoiceTransportError.microphonePermissionDenied
        }
        if permission == .notDetermined {
            let granted = await withCheckedContinuation { continuation in
                AVCaptureDevice.requestAccess(for: .audio) { granted in
                    continuation.resume(returning: granted)
                }
            }
            guard granted else { throw VoiceTransportError.microphonePermissionDenied }
        }

        let input = engine.inputNode
        let format = input.inputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw VoiceTransportError.audioFormatInvalid
        }

        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            guard let self, let channelData = buffer.floatChannelData else { return }
            let frameCount = Int(buffer.frameLength)
            let channelCount = Int(format.channelCount)
            let data = Data(
                bytes: channelData[0],
                count: frameCount * MemoryLayout<Float>.size
            )
            Task { @MainActor in
                guard self.isCapturing else { return }
                self.onAudioFrame?(data, format)
            }
            _ = channelCount // The first channel is forwarded to the provider.
        }

        do {
            try engine.start()
            isCapturing = true
        } catch {
            input.removeTap(onBus: 0)
            throw VoiceTransportError.microphoneUnavailable
        }
    }

    public func stop() {
        guard isCapturing else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        isCapturing = false
    }
}

/// System playback is kept separate from TTS synthesis so a provider can be
/// replaced without changing the Agent or task layers.
@MainActor
public final class MacAudioPlayback: NSObject, @preconcurrency AVAudioPlayerDelegate {
    public var onEvent: ((VoiceOutputEvent) -> Void)?
    private var player: AVAudioPlayer?

    public func play(data: Data) throws {
        stop()
        do {
            let player = try AVAudioPlayer(data: data)
            player.delegate = self
            self.player = player
            player.prepareToPlay()
            guard player.play() else { throw VoiceTransportError.playbackFailed("系统播放器未能开始") }
            onEvent?(.voiceOutputStarted)
        } catch let error as VoiceTransportError {
            throw error
        } catch {
            throw VoiceTransportError.playbackFailed(error.localizedDescription)
        }
    }

    public func stop() {
        guard player != nil else { return }
        player?.stop()
        player = nil
        onEvent?(.voiceOutputStopped)
    }

    public func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        self.player = nil
        onEvent?(flag ? .voiceOutputFinished : .error("音频未能完整播放"))
    }
}

/// The exact Aliyun real-time ASR WebSocket/event contract is intentionally
/// not guessed here. P0-02 must verify it before this adapter can transmit
/// microphone frames or claim partial/final transcript support.
@MainActor
public final class AliyunRealtimeASRClient: VoiceInputTransport {
    public init() {}

    public func startCapture(mode: VoiceCaptureMode) async throws {
        throw VoiceTransportError.providerContractNotVerified("阿里云实时 ASR")
    }

    public func stopCapture() async throws {}

    public func events() -> AsyncStream<VoiceInputEvent> {
        AsyncStream { continuation in
            continuation.finish()
        }
    }
}

/// TTS synthesis remains behind the same provider boundary. No local or
/// unverified service is silently substituted when the official contract is
/// unavailable.
@MainActor
public final class AliyunTTSClient: VoiceOutputTransport {
    public init() {}

    public func synthesizeAndPlay(text: String) async throws {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        throw VoiceTransportError.providerContractNotVerified("阿里云 TTS")
    }

    public func stopPlayback() {}

    public func events() -> AsyncStream<VoiceOutputEvent> {
        AsyncStream { continuation in
            continuation.finish()
        }
    }
}
