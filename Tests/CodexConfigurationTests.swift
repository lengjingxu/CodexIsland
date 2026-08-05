import Foundation
import Testing
@testable import CodexIsland

struct CodexConfigurationTests {
    @Test func defaultManagerProjectLivesOutsideUserRepositories() {
        let url = CodexIslandConfiguration.defaultManagerProjectURL
        #expect(url.path.contains("Library/Application Support/CodexIsland/ManagerProject"))
        #expect(!url.path.contains("/Desktop/codepro/"))
    }

    @Test func resolvedManagerProjectHonorsConfiguredPath() {
        let configuration = CodexIslandConfiguration(
            managerProjectPath: "~/Library/Application Support/CodexIsland/CustomManager"
        )
        #expect(configuration.resolvedManagerProjectURL.path.hasSuffix(
            "Library/Application Support/CodexIsland/CustomManager"
        ))
    }

    @Test func managerProjectBootstrapCreatesInstructionsOnce() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("CodexIslandTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let first = try CodexManagerProjectBootstrap.prepare(at: root)
        let instructions = first.appendingPathComponent("AGENTS.md")
        #expect(FileManager.default.fileExists(atPath: instructions.path))

        let original = try String(contentsOf: instructions, encoding: .utf8)
        try "user override".write(to: instructions, atomically: true, encoding: .utf8)
        _ = try CodexManagerProjectBootstrap.prepare(at: root)
        let after = try String(contentsOf: instructions, encoding: .utf8)
        #expect(after == "user override")
        #expect(original.contains("CodexIsland 管家 Agent"))
    }
}
