import Foundation
import Testing
@testable import CodexIsland

@Suite("DashScope realtime voice configuration")
struct DashScopeVoiceConfigurationTests {
    @Test("selects the Qwen3 realtime WebSocket endpoint")
    func selectsRealtimeEndpoint() throws {
        let configuration = try DashScopeVoiceConfiguration(environment: [
            "DASHSCOPE_API_KEY": "test-key",
            "DASHSCOPE_WORKSPACE_ID": "ws-test",
            "DASHSCOPE_REGION": "cn-beijing"
        ])

        #expect(configuration.asrModel == "qwen3-asr-flash-realtime")
        #expect(configuration.asrSampleRate == 16_000)
        #expect(configuration.realtimeEndpoint().absoluteString ==
                "wss://ws-test.cn-beijing.maas.aliyuncs.com/api-ws/v1/realtime?model=qwen3-asr-flash-realtime")
    }

    @Test("manual mode keeps realtime audio and disables server VAD")
    func manualModeDisablesServerVAD() throws {
        let configuration = try DashScopeVoiceConfiguration(environment: [
            "DASHSCOPE_API_KEY": "test-key",
            "DASHSCOPE_REALTIME_URL": "wss://example.invalid/api-ws/v1/realtime",
            "DASHSCOPE_ASR_MODE": "manual"
        ])

        #expect(configuration.asrUsesServerVAD == false)
        #expect(configuration.realtimeEndpoint().query?.contains("qwen3-asr-flash-realtime") == true)
    }
}
