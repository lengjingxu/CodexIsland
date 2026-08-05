import Testing
import Foundation
@testable import CodexIsland

@Suite("Agent voice state machine")
@MainActor
struct VoiceStateMachineTests {
    @Test("final transcript is sent once and reply is synthesized after completion")
    func finalTranscriptIsSentOnceAndAgentReplyIsSynthesizedAfterCompletion() async throws {
        let input = MockVoiceInput()
        let output = MockVoiceOutput()
        let agent = MockAgentTransport()
        let coordinator = VoiceSessionCoordinator(agent: agent, input: input, output: output)
        coordinator.start()

        await coordinator.armPushToTalk()
        #expect(coordinator.state == .listening)
        await coordinator.releasePushToTalk()
        input.emit(.finalTranscript("汇报任务"))
        input.emit(.finalTranscript("汇报任务"))
        try await Task.sleep(for: .milliseconds(20))
        #expect(agent.sentMessages == ["汇报任务"])

        agent.emit(CodexAgentEvent(kind: .messageStarted, turnId: "turn-1"))
        agent.emit(CodexAgentEvent(kind: .messageDelta, turnId: "turn-1", text: "当前"))
        agent.emit(CodexAgentEvent(kind: .messageDelta, turnId: "turn-1", text: "进行中"))
        agent.emit(CodexAgentEvent(kind: .messageCompleted, turnId: "turn-1"))
        try await Task.sleep(for: .milliseconds(20))

        #expect(output.synthesizedTexts == ["当前进行中"])
        coordinator.stop()
    }

    @Test("new input stops output and cancels the current Agent turn")
    func newInputStopsOutputAndCancelsAgentTurn() async {
        let input = MockVoiceInput()
        let output = MockVoiceOutput()
        let agent = MockAgentTransport()
        let coordinator = VoiceSessionCoordinator(agent: agent, input: input, output: output)
        coordinator.start()

        await coordinator.startHandsFree()
        #expect(output.stopCount == 1)
        #expect(agent.cancelCount == 1)
        coordinator.stop()
    }
}

@MainActor
private final class MockVoiceInput: VoiceInputTransport {
    private var continuation: AsyncStream<VoiceInputEvent>.Continuation?
    private(set) var mode: VoiceCaptureMode?

    func startCapture(mode: VoiceCaptureMode) async throws {
        self.mode = mode
        continuation?.yield(.voiceInputStarted)
    }

    func stopCapture() async throws {
        continuation?.yield(.voiceInputStopped)
    }

    func events() -> AsyncStream<VoiceInputEvent> {
        AsyncStream { continuation in
            self.continuation = continuation
        }
    }

    func emit(_ event: VoiceInputEvent) {
        continuation?.yield(event)
    }
}

@MainActor
private final class MockVoiceOutput: VoiceOutputTransport {
    private var continuation: AsyncStream<VoiceOutputEvent>.Continuation?
    private(set) var synthesizedTexts: [String] = []
    private(set) var stopCount = 0

    func synthesizeAndPlay(text: String) async throws {
        synthesizedTexts.append(text)
        continuation?.yield(.voiceOutputStarted)
    }

    func stopPlayback() {
        stopCount += 1
        continuation?.yield(.voiceOutputStopped)
    }

    func events() -> AsyncStream<VoiceOutputEvent> {
        AsyncStream { continuation in
            self.continuation = continuation
        }
    }
}

@MainActor
private final class MockAgentTransport: AgentChatTransport {
    private var continuation: AsyncStream<AgentChatEvent>.Continuation?
    private(set) var sentMessages: [String] = []
    private(set) var cancelCount = 0

    func connect(managerSessionId: String) async throws {}
    func loadHistory() async throws -> [AgentMessage] { [] }

    func sendMessage(_ text: String) async throws {
        sentMessages.append(text)
    }

    func cancelCurrentTurn() async {
        cancelCount += 1
    }

    func events() -> AsyncStream<AgentChatEvent> {
        AsyncStream { continuation in
            self.continuation = continuation
        }
    }

    func disconnect() {}

    func emit(_ event: AgentChatEvent) {
        continuation?.yield(event)
    }
}
