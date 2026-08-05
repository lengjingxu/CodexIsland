import Combine
import Foundation

/// Coordinates one Agent voice turn. TaskSession is never involved: voice is
/// another input/output surface for the manager AgentConversation only.
@MainActor
public final class VoiceSessionCoordinator: ObservableObject {
    @Published public private(set) var state: VoiceSessionState = .idle
    @Published public private(set) var partialTranscript = ""
    @Published public private(set) var finalTranscript = ""
    @Published public private(set) var errorMessage: String?

    private let agent: AgentChatTransport
    private let input: VoiceInputTransport
    private let output: VoiceOutputTransport
    private let talkHead: TalkHeadEventHub
    private var inputTask: Task<Void, Never>?
    private var outputTask: Task<Void, Never>?
    private var agentTask: Task<Void, Never>?
    private var currentAgentText = ""
    private var lastFinalTranscript: String?
    private var voiceTurnActive = false
    private var activeVoiceTurnID: String?
    private var voiceTurnGeneration = UUID()

    public init(
        agent: AgentChatTransport? = nil,
        input: VoiceInputTransport,
        output: VoiceOutputTransport,
        talkHead: TalkHeadEventHub? = nil
    ) {
        self.agent = agent ?? CodexAppServerClient.shared
        self.input = input
        self.output = output
        self.talkHead = talkHead ?? TalkHeadEventHub.shared
    }

    deinit {
        inputTask?.cancel()
        outputTask?.cancel()
        agentTask?.cancel()
    }

    public func start() {
        guard inputTask == nil else { return }
        observeInput()
        observeOutput()
        observeAgent()
    }

    public func stop() {
        inputTask?.cancel()
        outputTask?.cancel()
        agentTask?.cancel()
        inputTask = nil
        outputTask = nil
        agentTask = nil
        input.cancelCapture()
        output.stopPlayback()
        voiceTurnActive = false
        activeVoiceTurnID = nil
        state = .idle
        emitAvatarState()
    }

    public func armPushToTalk() async {
        guard state != .armed, state != .listening, state != .transcribing else { return }
        await interruptCurrentOutputAndTurn()
        lastFinalTranscript = nil
        state = .armed
        emitAvatarState()
        do {
            try await input.startCapture(mode: .pushToTalk)
            state = .listening
            talkHead.emit(.voiceInputStarted)
            emitAvatarState()
        } catch {
            fail(error)
        }
    }

    public func releasePushToTalk() async {
        guard state == .armed || state == .listening else { return }
        do {
            try await input.stopCapture()
            state = .transcribing
            emitAvatarState()
        } catch {
            fail(error)
        }
    }

    public func startHandsFree() async {
        guard state != .armed, state != .listening, state != .transcribing else { return }
        await interruptCurrentOutputAndTurn()
        lastFinalTranscript = nil
        do {
            try await input.startCapture(mode: .handsFree)
            state = .listening
            talkHead.emit(.voiceInputStarted)
            emitAvatarState()
        } catch {
            fail(error)
        }
    }

    public func stopHandsFree() async {
        guard state == .listening || state == .transcribing else { return }
        do {
            try await input.stopCapture()
            state = .idle
            emitAvatarState()
        } catch {
            fail(error)
        }
    }

    public func interrupt() async {
        await interruptCurrentOutputAndTurn()
        state = .interrupted
        talkHead.emit(.voiceOutputStopped)
        emitAvatarState()
    }

    private func observeInput() {
        let stream = input.events()
        inputTask = Task { @MainActor [weak self] in
            for await event in stream {
                guard !Task.isCancelled else { return }
                self?.handleInput(event)
            }
        }
    }

    private func observeOutput() {
        let stream = output.events()
        outputTask = Task { @MainActor [weak self] in
            for await event in stream {
                guard !Task.isCancelled else { return }
                self?.handleOutput(event)
            }
        }
    }

    private func observeAgent() {
        let stream = agent.events()
        agentTask = Task { @MainActor [weak self] in
            for await event in stream {
                guard !Task.isCancelled else { return }
                self?.handleAgent(event)
            }
        }
    }

    private func handleInput(_ event: VoiceInputEvent) {
        switch event {
        case .voiceInputStarted:
            state = .listening
            talkHead.emit(.voiceInputStarted)
        case let .partialTranscript(text):
            partialTranscript = text
            talkHead.emit(.voiceInputPartial(text))
        case let .finalTranscript(text):
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed != lastFinalTranscript else { return }
            lastFinalTranscript = trimmed
            finalTranscript = trimmed
            partialTranscript = ""
            voiceTurnActive = true
            activeVoiceTurnID = nil
            voiceTurnGeneration = UUID()
            state = .sending
            talkHead.emit(.voiceInputCompleted(trimmed))
            Task { @MainActor [weak self] in
                do {
                    try await self?.agent.sendMessage(trimmed)
                } catch {
                    self?.fail(error)
                }
            }
        case .voiceInputStopped:
            if state == .listening { state = .transcribing }
        case let .error(message):
            fail(VoiceTransportError.network(message))
        }
        emitAvatarState()
    }

    private func handleOutput(_ event: VoiceOutputEvent) {
        switch event {
        case .voiceOutputStarted:
            state = .agentSpeaking
            talkHead.emit(.voiceOutputStarted)
        case .voiceOutputStopped:
            talkHead.emit(.voiceOutputStopped)
        case .voiceOutputFinished:
            state = .idle
            emitAvatarState()
        case let .error(message):
            fail(VoiceTransportError.playbackFailed(message))
        }
    }

    private func handleAgent(_ event: AgentChatEvent) {
        guard voiceTurnActive else { return }
        if let activeVoiceTurnID,
           let eventTurnID = event.turnId,
           activeVoiceTurnID != eventTurnID {
            return
        }

        switch event.kind {
        case .messageStarted:
            currentAgentText = ""
            activeVoiceTurnID = event.turnId
            state = .sending
            emitAvatarState()
        case .messageDelta:
            let delta = event.text ?? ""
            currentAgentText.append(delta)
            talkHead.emit(.agentMessageDelta(delta))
        case .messageCompleted:
            let completedText = currentAgentText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !completedText.isEmpty else { return }
            currentAgentText = ""
            activeVoiceTurnID = nil
            voiceTurnActive = false
            let generation = voiceTurnGeneration
            talkHead.emit(.agentMessageCompleted(completedText))
            Task { @MainActor [weak self] in
                do {
                    try await self?.output.synthesizeAndPlay(text: completedText)
                } catch {
                    // Text remains available even when the provider is blocked
                    // or playback fails; never claim that audio was spoken.
                    guard let self, self.voiceTurnGeneration == generation else { return }
                    self.fail(error)
                }
            }
        case .error:
            fail(VoiceTransportError.network(event.text ?? "Agent 语音轮次失败"))
        default:
            break
        }
    }

    private func interruptCurrentOutputAndTurn() async {
        input.cancelCapture()
        output.stopPlayback()
        await agent.cancelCurrentTurn()
        currentAgentText = ""
        voiceTurnActive = false
        activeVoiceTurnID = nil
        voiceTurnGeneration = UUID()
        partialTranscript = ""
        talkHead.emit(.voiceOutputStopped)
    }

    private func fail(_ error: Error) {
        voiceTurnActive = false
        activeVoiceTurnID = nil
        state = .error
        errorMessage = error.localizedDescription
        talkHead.emit(.avatarStateChanged(VoiceSessionState.error.rawValue))
    }

    private func emitAvatarState() {
        talkHead.emit(.avatarStateChanged(state.rawValue))
    }
}
