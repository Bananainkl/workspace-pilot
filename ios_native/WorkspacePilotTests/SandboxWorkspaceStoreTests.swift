import Foundation
import Testing
@testable import WorkspacePilot

struct SandboxWorkspaceStoreTests {
    @Test func createProjectWriteReadAndApplyPatch() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "workspace-pilot-ws-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = SandboxWorkspaceStore(rootURL: root)
        let slug = SandboxWorkspaceStore.sanitizeSlug("Q4 Script Demo")
        _ = try await store.ensureProject(slug: slug, displayName: "Q4 Script Demo", goal: "Build Python analyzer")

        let writeMsg = try await store.writeTextFile(
            projectSlug: slug,
            relativePath: "src/calc.py",
            content: "def total(a, b):\r\n    return a + b\r\n"
        )
        #expect(writeMsg.contains("src/calc.py"))

        let readOut = try await store.readFileWithLineNumbers(projectSlug: slug, relativePath: "src/calc.py")
        #expect(readOut.contains("1: def total(a, b):"))
        #expect(readOut.contains("2:     return a + b"))

        let patch = """
        *** Begin Patch
        *** Update File: src/calc.py
        @@ def total(a, b):
         def total(a, b):
        -    return a + b
        +    return a + b + 10
        *** Add File: README.md
        +# Q4 Script Demo
        *** End Patch
        """
        let patchMsg = try await store.applyPatch(projectSlug: slug, patchText: patch)
        #expect(patchMsg.contains("U src/calc.py (+1/-1)"))
        #expect(patchMsg.contains("A README.md (+1)"))

        let updatedURL = try await store.resolveFileURL(projectSlug: slug, relativePath: "src/calc.py", mustExist: true)
        let updatedText = try String(contentsOf: updatedURL, encoding: .utf8)
        #expect(updatedText == "def total(a, b):\r\n    return a + b + 10\r\n")

        let anchor = await store.renderWorkspaceAnchor(projectSlug: slug) ?? ""
        #expect(anchor.contains("<workspace-pilot-workspace-anchor project=\"\(slug)\">"))
        #expect(anchor.contains("src/calc.py"))
        #expect(anchor.contains("Build Python analyzer"))

        let movedPatch = """
        *** Begin Patch
        *** Update File: README.md
        *** Move to: docs/README.md
        *** Delete File: src/calc.py
        *** End Patch
        """
        let moveMsg = try await store.applyPatch(projectSlug: slug, patchText: movedPatch)
        #expect(moveMsg.contains("M README.md -> docs/README.md"))
        #expect(moveMsg.contains("D src/calc.py"))
    }

    @Test func traversalAndSymlinkEscapesAreRejected() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "workspace-pilot-ws-guard-\(UUID().uuidString)", directoryHint: .isDirectory)
        let outside = FileManager.default.temporaryDirectory
            .appending(path: "workspace-pilot-ws-out-\(UUID().uuidString).txt")
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: outside)
        }

        let store = SandboxWorkspaceStore(rootURL: root)
        let projectDir = try await store.ensureProject(slug: "SafeProj")
        try Data("secret".utf8).write(to: outside)
        let escapeLink = projectDir.appending(path: "escape.txt")
        try FileManager.default.createSymbolicLink(at: escapeLink, withDestinationURL: outside)

        do {
            _ = try await store.readFileWithLineNumbers(projectSlug: "SafeProj", relativePath: "../etc/passwd")
            Issue.record("Expected parent traversal error")
        } catch {}

        do {
            _ = try await store.readFileWithLineNumbers(projectSlug: "SafeProj", relativePath: "escape.txt")
            Issue.record("Expected symlink escape error")
        } catch {}
    }

    @Test func hkTraditionalConsistencyAndWorkspaceToolsSchema() {
        let labels = AppAppearanceMode.allCases.map(\.label)
        #expect(labels == ["系統預設", "淺色", "深色"])
        #expect(BuiltInSkill.catalog.count == 5)
        for skill in BuiltInSkill.catalog {
            #expect(!skill.title.contains("设") && !skill.title.contains("网") && !skill.title.contains("项"))
        }
        let toolNames = OpenAIRelayClient.nativeToolsSchema.compactMap { entry -> String? in
            (entry["function"] as? [String: Any])?["name"] as? String
        }
        #expect(toolNames.contains("workspace_list"))
        #expect(toolNames.contains("workspace_read"))
        #expect(toolNames.contains("workspace_write"))
        #expect(toolNames.contains("apply_patch"))
        #expect(toolNames.contains("workspace_eval_js"))
    }

    @Test func evalJavaScriptRunsMathReadsSandboxFileAndBlocksTraversal() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "workspace-pilot-ws-js-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = SandboxWorkspaceStore(rootURL: root)
        _ = try await store.ensureProject(slug: "CalcProj")
        _ = try await store.writeTextFile(
            projectSlug: "CalcProj",
            relativePath: "data/rates.csv",
            content: "year,rate\n1,4.5\n10,5.8\n"
        )

        let out = try await store.evalJavaScript(
            projectSlug: "CalcProj",
            code: """
            const files = listFiles();
            const csv = readFile('data/rates.csv').trim().split('\\n');
            const r10 = parseFloat(csv[2].split(',')[1]);
            const fv = Math.round(100000 * Math.pow(1 + r10 / 100, 10));
            console.log('files=' + files.length + ',fv=' + fv);
            fv;
            """
        )
        #expect(out.contains("files=2,fv=175734"))
        #expect(out.contains("Result: 175734"))

        do {
            _ = try await store.evalJavaScript(projectSlug: "CalcProj", code: "readFile('../secret.txt')")
            Issue.record("Expected traversal guard failure")
        } catch {}
    }
}
