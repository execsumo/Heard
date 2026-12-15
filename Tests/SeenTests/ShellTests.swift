import Foundation
@testable import SeenKit

let shellTests: [TestCase] = [
    TestCase("PushTemplate rendering") {
        let paths = ["/tmp/file 1.png", "/tmp/file'2.png"]
        let text = "Hello 'world'"
        
        let pathRender = PushTemplate.render("cmd {path}", paths: paths, text: text)
        try expectEqual(pathRender, "cmd '/tmp/file 1.png'")
        
        let pathsRender = PushTemplate.render("cmd {paths}", paths: paths, text: text)
        try expectEqual(pathsRender, "cmd '/tmp/file 1.png' '/tmp/file'\\''2.png'")
        
        let textRender = PushTemplate.render("cmd {text}", paths: paths, text: text)
        try expectEqual(textRender, "cmd 'Hello '\\''world'\\'''")
        
        let unknown = PushTemplate.render("cmd {unknown}", paths: paths, text: text)
        try expectEqual(unknown, "cmd {unknown}")
    },
    
    TestCase("PushPipeline mock runner") {
        actor MockProcessRunner: ProcessRunning {
            var calls: [(String, [String])] = []
            func run(_ executable: String, _ arguments: [String]) async throws -> Int32 {
                calls.append((executable, arguments))
                return 0
            }
        }
        
        let runner = MockProcessRunner()
        let pipeline = PushPipeline(processRunner: runner)
        let result = CaptureResult(items: [
            .init(path: "/a", sourceLabel: "s", width: 1, height: 1, byteSize: 1, text: "t")
        ], timestamp: Date())
        
        try await pipeline.push(result, to: .commandTemplate("cmd {path} {text}"))
        let calls1 = await runner.calls
        try expectEqual(calls1.count, 1)
        try expectEqual(calls1[0].0, "/bin/zsh")
        try expectEqual(calls1[0].1, ["-lc", "cmd '/a' 't'"])
        
        try await pipeline.push(result, to: .tmuxPane(pane: "1.1", template: "cmd {path}"))
        let calls2 = await runner.calls
        try expectEqual(calls2.count, 2)
        try expectEqual(calls2[1].0, "/usr/bin/env")
        try expectEqual(calls2[1].1, ["tmux", "send-keys", "-t", "1.1", "cmd '/a'", "Enter"])
    },
    
    TestCase("CaptureConfigBox: provider sees live updates") {
        let box = CaptureConfigBox(CaptureConfiguration(saveDirectoryPath: "/tmp/first"))
        // The provider closure is built once at composition time; it must
        // keep tracking later updates, not freeze the launch snapshot.
        let provider: @Sendable () -> CaptureConfiguration = { box.current() }
        try expectEqual(provider().saveDirectoryPath, "/tmp/first")

        box.update(CaptureConfiguration(saveDirectoryPath: "/tmp/second"))
        try expectEqual(provider().saveDirectoryPath, "/tmp/second")
        try expectEqual(box.current().saveDirectoryPath, "/tmp/second")
    },

    TestCase("capture configuration: PNG at 1568 px by default") {
        // Encoding is the built-in default: PNG at 1568 px, never persisted.
        let config = CaptureConfiguration()
        try expectEqual(config.defaultFormat, .png)
        try expectEqual(config.defaultMaxDimension, 1568)
        try expectEqual(config.defaultQuality, 0.75)
    },

    TestCase("HumanCapture: hotkey/menu captures override the agent token budget") {
        // The person at the keyboard is not paying tokens by image dimension,
        // so human-triggered captures get 2K rather than the 1568 px agent cap.
        let req = HumanCapture.request(output: .both)
        try expectEqual(req.maxDimension, 2048)
        try expectEqual(req.maxDimension != nil, true)
        try expectEqual(req.output, .both)
        // Format stays nil so human captures still follow the PNG default.
        try expectEqual(req.format == nil, true)

        // The 2K cap must actually be larger than the agent default, or this
        // whole policy is a no-op.
        try expect(HumanCapture.maxDimension > 1568)
    },

    TestCase("HumanCapture: target and output pass through") {
        let targeted = HumanCapture.request(target: .app("Chrome"), output: .text)
        try expectEqual(targeted.target, .app("Chrome"))
        try expectEqual(targeted.output, .text)
        try expectEqual(targeted.maxDimension, 2048)

        // No target means all displays, matching CaptureRequest's own default.
        let untargeted = HumanCapture.request(output: .image)
        try expectEqual(untargeted.target, .allDisplays)
    }
]
