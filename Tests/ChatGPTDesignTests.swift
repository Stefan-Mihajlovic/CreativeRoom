import XCTest
import PDFKit
import CoreText
@testable import CreativeRoom

final class ChatGPTDesignTests: XCTestCase {
    func testChatPreviewUsesCurrentCanvasPixelsAtNestedSelection() throws {
        let parent = Layer(kind: .frame, name: "Panel", x: -900, y: 1200, width: 180, height: 120, fill: "FF0000")
        var child = Layer(kind: .rectangle, name: "Overlay", x: 30, y: 20, width: 60, height: 30, fill: "0000FF")
        child.parentID = parent.id
        child.opacity = 0.5
        var board = Artboard(layers: [parent, child])
        func sample() throws -> NSColor {
            let parts = try AssistantTarget(board: board, root: child.id).visualContext()
            guard case .picture(let bytes, "image/png") = parts.last else { throw CocoaError(.fileReadCorruptFile) }
            let image = try XCTUnwrap(NSBitmapImageRep(data: bytes))
            XCTAssertEqual(image.pixelsWide, 120)
            XCTAssertEqual(image.pixelsHigh, 60)
            return try XCTUnwrap(image.colorAt(x: 60, y: 30)?.usingColorSpace(.sRGB))
        }
        let first = try sample()
        XCTAssertGreaterThan(first.redComponent, 0.2)
        XCTAssertGreaterThan(first.blueComponent, 0.2)
        board.layers[0].fill = "00FF00"
        let next = try sample()
        XCTAssertLessThan(next.redComponent, 0.05)
        XCTAssertGreaterThan(next.greenComponent, 0.2)
    }

    func testReopenedLayerChatAndScopedClear() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("Design.creativeroom"), moved = dir.appendingPathComponent("Renamed.creativeroom")
        var doc = DesignChatDocumentIdentity()
        let originalID = doc.id
        doc.attach(source, defaults: defaults)
        XCTAssertEqual(doc.id, originalID) // Chat started before the first save.
        let layer = UUID(), sibling = UUID()
        func key(_ doc: DesignChatDocumentIdentity, _ layer: UUID) -> String { "\(doc.id)/\(layer)/codex/test-account" }
        let first = DesignChatState(directory: dir)
        first.append(.user, "Move title", in: key(doc, layer))
        var work = DesignChatWork()
        work.step("Preparing design context")
        work.finished = work.started.addingTimeInterval(7)
        first.append(.assistant, "Moved", in: key(doc, layer), work: work)
        first.append(.user, "Keep this", in: key(doc, sibling))

        DesignChatDocumentIdentity.moved(from: source, to: moved, defaults: defaults)
        var next = DesignChatDocumentIdentity()
        next.attach(moved, defaults: defaults)
        let reopened = DesignChatState(directory: dir)
        let conversation = key(next, layer)
        reopened.load(conversation)
        XCTAssertEqual(reopened.threads[conversation]?.map(\.text), ["Move title", "Moved"])
        XCTAssertEqual(reopened.threads[conversation]?.map(\.id), first.threads[conversation]?.map(\.id))
        XCTAssertNil(reopened.threads[conversation]?.first?.work)
        let saved = try XCTUnwrap(reopened.threads[conversation]?.last?.work)
        XCTAssertEqual(saved.entries.first?.text, "Preparing design context")
        XCTAssertEqual(saved.finished?.timeIntervalSince(saved.started), 7)
        reopened.clear(conversation)
        let fresh = DesignChatState(directory: dir)
        fresh.load(conversation)
        fresh.load(key(next, sibling))
        XCTAssertEqual(fresh.threads[conversation]?.count, 0)
        XCTAssertEqual(fresh.threads[key(next, sibling)]?.first?.text, "Keep this")

        var copy = DesignChatDocumentIdentity()
        copy.attach(dir.appendingPathComponent("Copy.creativeroom"), defaults: defaults)
        fresh.load(key(copy, sibling))
        XCTAssertEqual(fresh.threads[key(copy, sibling)]?.count, 0)
    }


    private let frame = Layer(kind: .frame, name: "Phone", x: 100, y: 200, width: 390, height: 844)
    private func edits(_ operations: String) throws -> AssistantEdits {
        try JSONDecoder().decode(AssistantEdits.self, from: Data("{\"summary\":\"Done\",\"operations\":[\(operations)]}".utf8))
    }

    @MainActor func testGenerateEditAfterManualChangeAndUndo() throws {
        let outside = Layer(kind: .text, name: "Other", x: 0, y: 0, width: 100, height: 30)
        let page = Artboard(layers: [frame, outside])
        let target = try AssistantTarget(board: page, root: frame.id)
        let generated = try edits("""
        {"action":"update","id":"root","axis":"vertical","padding":20,"gap":8},
        {"action":"create","id":"button","parent":"root","kind":"frame","name":"Button","fill":"222222","widthMode":"fill","height":52,"axis":"horizontal","horizontalAlign":"center","verticalAlign":"center","padding":0},
        {"action":"create","id":"label","parent":"button","kind":"text","text":"Continue","fontSize":16,"fill":"FFFFFF","width":90}
        """)
        var board = try generated.applied(to: page, target: target)
        board.reflow()
        XCTAssertEqual(board.layers[2].parentID, frame.id)
        XCTAssertEqual(board.layers[2].width, 350)
        XCTAssertEqual(board.layers[3].parentID, board.layers[2].id)
        board.layers[2].corner = 11
        let label = board.layers[3].id
        let latest = try AssistantTarget(board: board, root: frame.id)
        let context = try latest.context()
        XCTAssertTrue(context.contains("Continue"))
        XCTAssertFalse(context.contains(outside.id.uuidString))
        let rename = try edits(#"{"action":"update","id":"\#(label)","text":"Sign in"}"#)
        let next = try rename.applied(to: board, target: latest)
        XCTAssertEqual(next.layers[3].id, label)
        XCTAssertEqual(next.layers[3].text, "Sign in")
        XCTAssertEqual(next.layers[2].corner, 11)
        XCTAssertEqual(next.layers[1], outside)

        let doc = RoomDocument()
        doc.undoManager = UndoManager()
        var design = Design(); design.boards = [board]
        doc.loadTemplate(design)
        var updated = design; updated.boards = [next]
        doc.undoManager?.beginUndoGrouping()
        doc.replace(with: updated)
        doc.undoManager?.endUndoGrouping()
        XCTAssertEqual(try Design.decode(updated.encoded()).boards[0], next)
        doc.undoManager?.undo()
        XCTAssertEqual(doc.design, design)
    }

    @MainActor func testAssistantReplyUsesDocumentUndoAndRedoWhileChatHasFocus() throws {
        let doc = RoomDocument()
        let undo = try XCTUnwrap(doc.undoManager)
        let entry = DesignChatTextView()
        let typing = try XCTUnwrap(entry.undoManager)
        func command(redo: Bool = false) -> UndoManager? {
            RoomCommands.historyManager(redo: redo, responder: entry, document: undo)
        }
        let base = doc.design
        var manual = base
        manual.boards[0].name = "Manual edit"
        doc.replace(with: manual)
        let target = AssistantTarget(document: manual, page: manual.boards[0])
        let proposal = try edits("""
        {"action":"create","kind":"frame","id":"card","name":"Card","width":200,"height":120},
        {"action":"create","kind":"rectangle","parent":"card","id":"tile","width":40,"height":40}
        """)
        var generated = manual
        generated.boards[0] = try proposal.applied(to: manual.boards[0], target: target)
        let reply = UUID(), key = RoomDocument.assistantReplyKey
        XCTAssertTrue(doc.applyAssistantChange(generated, reply: reply))
        XCTAssertFalse(doc.applyAssistantChange(generated, reply: UUID()))
        XCTAssertEqual(undo.undoActionUserInfoValue(forKey: key) as? UUID, reply)
        XCTAssertEqual(undo.undoActionName, "AI edit")

        var later = generated
        later.boards[0].layers[0].x += 12
        doc.replace(with: later)
        XCTAssertNil(undo.undoActionUserInfoValue(forKey: key))
        XCTAssertTrue(command() === undo)
        command()?.undo()
        XCTAssertEqual(doc.design, generated)
        XCTAssertEqual(undo.undoActionUserInfoValue(forKey: key) as? UUID, reply)
        command()?.undo()
        XCTAssertEqual(doc.design, manual)
        XCTAssertEqual(undo.redoActionUserInfoValue(forKey: key) as? UUID, reply)
        XCTAssertNil(undo.undoActionUserInfoValue(forKey: key))
        XCTAssertTrue(command(redo: true) === undo)
        command(redo: true)?.redo()
        XCTAssertEqual(doc.design, generated)
        XCTAssertEqual(undo.undoActionUserInfoValue(forKey: key) as? UUID, reply)

        typing.beginUndoGrouping()
        typing.registerUndo(withTarget: entry) { _ in }
        typing.endUndoGrouping()
        XCTAssertTrue(command() === typing)
        typing.removeAllActions()
        command()?.undo()
        command()?.undo()
        XCTAssertEqual(doc.design, base)
        doc.replace(with: later)
        XCTAssertNil(undo.redoActionUserInfoValue(forKey: key))
        XCTAssertFalse(undo.canRedo)
    }

    func testCompactGeneratedHeaderAndSecondaryButtonFitAfterNativeReflow() throws {
        let board = Artboard(layers: [frame]), target = try AssistantTarget(board: board, root: frame.id)
        let proposal = try edits("""
        {"action":"create","id":"header","parent":"root","kind":"frame","width":346,"height":36,"axis":"horizontal","verticalAlign":"center","spaceBetween":true},
        {"action":"create","id":"brand","parent":"header","kind":"text","text":"iPhone","fontSize":23,"width":120,"height":34},
        {"action":"create","id":"badge","parent":"header","kind":"frame","width":112,"height":28},
        {"action":"create","id":"secondary","parent":"root","kind":"frame","width":346,"height":30,"y":700,"axis":"horizontal","padding":24,"verticalAlign":"center","horizontalAlign":"center"},
        {"action":"create","id":"compare","parent":"secondary","kind":"text","text":"Compare all models","fontSize":16,"width":220,"height":22}
        """)
        var result = try proposal.applied(to: board, target: target)
        result.reflow()
        let scene = result.scene
        for text in scene.ordered.filter({ $0.layer.kind == .text }) {
            XCTAssertTrue(text.clip.contains(text.rect))
        }
        XCTAssertEqual(result.layers[2].y, 1)
        XCTAssertEqual(result.layers[5].y, 4)
        XCTAssertEqual(result.layers[4].stack?.padding, 24) // horizontal inset survives
    }

    func testRejectsNewlyCroppedTextButKeepsIntentionalIllustrationMask() throws {
        let board = Artboard(layers: [frame]), target = try AssistantTarget(board: board, root: frame.id)
        let cropped = try edits(#"{"action":"create","id":"label","kind":"text","text":"Hidden","name":"Footer","y":839,"fontSize":18,"height":25}"#)
        XCTAssertThrowsError(try cropped.applied(to: board, target: target)) { error in
            XCTAssertTrue((error as? AssistantLayoutProblem)?.details.contains("Footer") == true)
        }
        let art = try edits(#"{"action":"create","id":"art","kind":"ellipse","width":200,"height":200,"x":350}"#)
        XCTAssertNoThrow(try art.applied(to: board, target: target))
    }

    func testUsageUsesCodexBucketAndOnlyReportedWindows() {
        let short: [String: Any] = ["usedPercent": 17, "windowDurationMins": 300, "resetsAt": 1800000000.0]
        let week: [String: Any] = ["usedPercent": 65, "windowDurationMins": 10080]
        let windows = CodexUsageWindow.parse(["rateLimits": ["primary": week], "rateLimitsByLimitId": ["codex": ["primary": short, "secondary": week]]])
        XCTAssertEqual(windows.map(\.remaining), [83,35])
        XCTAssertEqual(windows.map(\.title), ["5-hour","Weekly"])
        XCTAssertNotNil(windows.first?.resetsAt)
        XCTAssertEqual(CodexUsageWindow.parse(["rateLimits": ["primary": week, "secondary": NSNull()]]).count, 1)
        XCTAssertTrue(CodexUsageWindow.parse(["rateLimits": ["primary": ["usedPercent": -1]]]).isEmpty)
    }

    func testRejectsEscapingLockedAndStaleEdits() throws {
        let outside = Layer(kind: .rectangle, name: "Outside", x: 0, y: 0, width: 50, height: 50)
        var locked = outside
        locked.id = UUID(); locked.parentID = frame.id; locked.locked = true
        let page = Artboard(layers: [frame, locked, outside])
        let target = try AssistantTarget(board: page, root: frame.id)
        for id in [outside.id.uuidString, locked.id.uuidString, "root"] {
            let edit = try edits(#"{"action":"update","id":"root","fill":"FF0000"},{"action":"delete","id":"\#(id)"}"#)
            XCTAssertThrowsError(try edit.applied(to: page, target: target))
        }
        var changed = page; changed.layers[0].width += 1
        let edit = try edits(#"{"action":"update","id":"root","fill":"FF0000"}"#)
        XCTAssertThrowsError(try edit.applied(to: changed, target: target))
    }

    func testWorkMarkdownWhileStreamingAndAfterCompletion() {
        for input in ["**Planning", "**Planning*", "**Planning**"] {
            let shown = DesignChatMarkdown.render(input, streaming: true)
            XCTAssertEqual(String(shown.characters), "Planning")
            XCTAssertEqual(shown.runs.first?.inlinePresentationIntent, .stronglyEmphasized)
        }
        let finished = DesignChatMarkdown.render("**Planning**\nUse `button`")
        XCTAssertEqual(String(finished.characters), "Planning\nUse button")
        XCTAssertEqual(finished.runs.last?.inlinePresentationIntent, .code)
    }

    func testStreamRequiresCompletionAndHandlesMidstreamQuota() throws {
        var parser = DesignResponseStream()
        let fragment = #"data: {"type":"response.output_text.delta","delta":"{\"summary\":\"ok\",\"operations\":[]}"}"#
        XCTAssertNil(try parser.consume(fragment))
        XCTAssertNil(try parser.consume("data: [DONE]"))
        XCTAssertEqual(try parser.consume(#"data: {"type":"response.completed"}"#)?.summary, "ok")
        XCTAssertThrowsError(try parser.consume(#"data: {"type":"response.failed","response":{"error":{"code":"subscription_sharing_usage_limit_exceeded"}}}"#))
    }

    func testOnlyPublicProgressReachesWorkHistory() throws {
        var codex = CodexEditResult(turnID: "turn", threadID: "thread")
        var work = DesignChatWork()
        func event(_ method: String, _ fields: [String: Any], turn: String = "turn") throws {
            var params = fields
            params["threadId"] = "thread"
            params["turnId"] = turn
            _ = try codex.consume(["method": method, "params": params])
            for update in codex.progress { work.record(update) }
        }
        let part: [String: Any] = ["itemId": "r", "summaryIndex": 0, "delta": "Checking"]
        try event("item/reasoning/summaryTextDelta", part, turn: "other")
        try event("item/reasoning/textDelta", ["itemId": "r", "delta": "private"])
        XCTAssertTrue(work.entries.isEmpty)
        try event("item/reasoning/summaryTextDelta", part)
        XCTAssertEqual(work.entries.first?.text, "Checking")
        try event("item/completed", ["item": ["type": "reasoning", "id": "r",
                                               "summary": ["Checking spacing"], "content": ["private"]]])
        try event("item/started", ["item": ["type": "agentMessage", "phase": "commentary", "id": "c"]])
        try event("item/agentMessage/delta", ["itemId": "c", "delta": "Aligning the title"])
        try event("item/agentMessage/delta", ["itemId": "answer", "delta": "{"])
        XCTAssertEqual(work.entries.map(\.text), ["Checking spacing", "Aligning the title"])

        var stream = DesignResponseStream()
        _ = try stream.consume(#"data: {"type":"response.reasoning_summary_text.delta","item_id":"s","summary_index":0,"delta":"Reviewing"}"#)
        work.record(try XCTUnwrap(stream.progress))
        _ = try stream.consume(#"data: {"type":"response.reasoning_summary_text.done","item_id":"s","summary_index":0,"text":"Reviewing contrast"}"#)
        work.record(try XCTUnwrap(stream.progress))
        _ = try stream.consume(#"data: {"type":"response.reasoning_text.delta","delta":"private"}"#)
        XCTAssertNil(stream.progress)
        XCTAssertEqual(work.entries.map(\.text), ["Checking spacing", "Aligning the title", "Reviewing contrast"])
    }

    func testPlanCatalogAndStreamingRequestProduceNativeChanges() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PlanProtocol.self]
        let client = ChatGPTDesignClient(session: URLSession(configuration: config))
        let catalog = try await client.models(token: "fixture")
        XCTAssertEqual(catalog.map(\.slug), ["design-test"])
        let board = Artboard(layers: [frame])
        let target = try AssistantTarget(board: board, root: frame.id)
        let result = try await client.generate(token: "fixture", model: catalog[0].slug,
            context: target.context(), history: [], prompt: "Rename this frame")
        _ = try await client.generate(token: "fixture", model: catalog[0].slug, context: target.context(), history: [],
                                      prompt: "Use reference", references: [.picture(Data([1, 2, 3]), mime: "image/png")])
        let updated = try result.applied(to: board, target: target)
        XCTAssertEqual(updated.layers.first?.id, frame.id)
        XCTAssertEqual(updated.layers.first?.name, "Library")
    }

    func testAntigravityPickerGroupsOnlyRealModelVariants() {
        let models = [
            ("neon-xhigh", "Neon (XHigh)"), ("neon-low", "Neon (Low)"),
            ("orch-n", "Orchestrator (Neon)"), ("orch-c", "Orchestrator (Carbon)"),
            ("custom-model", "Custom (Preview)")
        ].map { ChatGPTModel(slug: $0.0, display_name: $0.1, visibility: nil) }
        let families = AntigravityModelFamily.groups(in: models)
        XCTAssertEqual(families.map(\.name), ["Neon", "Orchestrator", "Custom (Preview)"])
        XCTAssertEqual(families[0].orderedVariants.map(\.slug), ["neon-low", "neon-xhigh"])
        XCTAssertEqual(families[0].variantName(models[0]), "Extra High")
        XCTAssertEqual(families[1].variantName(models[3]), "Carbon")
        XCTAssertTrue(families[1].isOrchestrator)
        XCTAssertEqual(families[2].variants.first?.slug, "custom-model")
    }

    func testAntigravityUsesGoogleAuthModelsAndReportsActualTurnUsage() async throws {
        let fixture = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: fixture) }
        let script = #"""
        #!/usr/bin/python3
        import json, sys
        def send(message):
            print(json.dumps(dict(jsonrpc="2.0", **message)), flush=True)
        for line in sys.stdin:
            req = json.loads(line)
            assert req["jsonrpc"] == "2.0"
            method, params = req["method"], req["params"]
            if method == "initialize":
                result = {"protocolVersion": 1}
            elif method == "authenticate":
                assert params["methodId"] == "oauth-personal"
                result = {}
            elif method == "session/new":
                result = {"sessionId": "s", "_meta":{"antigravity":{"tier":{"name":"Example plan"}}},
                          "models":{"currentModelId":"chosen","availableModels":[{"modelId":"first"},{"modelId":"chosen","name":"Chosen"}]}}
            elif method == "session/set_model":
                assert params["modelId"] == "chosen"
                result = {}
            elif method == "session/prompt":
                assert any("Final page sentinel" in part.get("text", "") for part in params["prompt"])
                assert sum(part["type"] == "image" for part in params["prompt"]) == 22
                assert params["prompt"][-1] == {"type":"image","mimeType":"image/png","data":"AQI="}
                for kind, text in [("agent_thought_chunk","ignore"), ("agent_message_chunk",'{"summary":"Done",'), ("agent_message_chunk",'"operations":[]}')]:
                    send({"method":"session/update","params":{"sessionId":"s","update":{"sessionUpdate":kind,"content":{"type":"text","text":text}}}})
                result = {"stopReason":"end_turn","usage":{"totalTokens":123}}
            else:
                sys.exit(2)
            send({"id":req["id"],"result":result})
        """#
        try script.write(to: fixture, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fixture.path)
        let client = AntigravityDesignClient(binaryOverride: fixture)
        let status = try await client.status(signIn: true)
        XCTAssertEqual(status.plan, "Example plan")
        XCTAssertEqual(status.models.first?.slug, "chosen")
        let bytes = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 240, height: 100)
        let sink = try XCTUnwrap(CGDataConsumer(data: bytes))
        let pdf = try XCTUnwrap(CGContext(consumer: sink, mediaBox: &box, nil))
        for page in 1...21 {
            pdf.beginPDFPage(nil)
            pdf.textPosition = CGPoint(x: 10, y: 50)
            let line = NSAttributedString(string: page == 21 ? "Final page sentinel" : "Body", attributes: [.font: NSFont.systemFont(ofSize: 12)])
            CTLineDraw(CTLineCreateWithAttributedString(line), pdf)
            pdf.endPDFPage()
        }
        pdf.closePDF()
        let parts = try DesignChatAttachment.parts([.init(name: "Long.pdf", kind: .pdf, data: bytes as Data)])
        let (edit, usage) = try await client.generate(model: "chosen", context: "{}", history: [], prompt: "Review",
                                                       references: parts + [.picture(Data([1, 2]), mime: "image/png")])
        XCTAssertEqual(edit.summary, "Done")
        XCTAssertEqual(usage, 123)
    }

    func testLiveAntigravityDesignEdit() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["CREATIVEROOM_TEST_GOOGLE_ACCOUNT"] == "1",
                          "Requires an explicitly selected live Antigravity account.")
        let client = AntigravityDesignClient()
        let catalog = try await client.status()
        let model = try XCTUnwrap(catalog.models.first)
        let page = Artboard(layers: [frame])
        let target = try AssistantTarget(board: page, root: frame.id)
        let (edits, usage) = try await client.generate(model: model.slug, context: target.context(), history: [],
                                                       prompt: "Rename the selected frame to Google Test. Only update its name.",
                                                       references: [])
        let changed = try edits.applied(to: page, target: target)
        XCTAssertEqual(changed.layers.first?.name, "Google Test")
        XCTAssertGreaterThan(try XCTUnwrap(usage), 0)
    }

    @MainActor func testCodexStdioLoadsBusinessModelsAndAppliesCompletedTurn() async throws {
        let fixture = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: fixture) }
        let script = #"""
        #!/bin/sh
        while IFS= read -r msg; do
            case "$msg" in
            *'"initialize"'*) printf '%s\n' '{"id":1,"result":{}}' ;;
            *'"account/read"'*|*'account\/read'*) printf '%s\n' '{"id":2,"result":{"account":{"type":"chatgpt","planType":"business","email":"designer@example.test"}}}' ;;
            *'model/list'*|*'model\/list'*) printf '%s\n' '{"id":3,"result":{"data":[{"model":"test-model","displayName":"Test","isDefault":true,"supportedReasoningEfforts":[{"reasoningEffort":"low"},{"reasoningEffort":"high"}],"defaultReasoningEffort":"low","serviceTiers":[{"id":"priority","name":"Fast","description":"Faster responses"}]},{"model":"chosen-model","displayName":"Second"}],"nextCursor":null}}' ;;
            *'thread/start'*|*'thread\/start'*)
                case "$msg" in *'"model":"chosen-model"'*) ;; *) exit 7 ;; esac
                printf '%s\n' '{"id":3,"result":{"thread":{"id":"thread1"}}}' ;;
            *'turn/start'*|*'turn\/start'*)
                case "$msg" in *'"effort":"high"'*) ;; *) exit 3 ;; esac
                case "$msg" in *'"serviceTier":"priority"'*) ;; *) exit 4 ;; esac
                case "$msg" in *localImage*) ;; *) exit 5 ;; esac
                test -f "$(find . -name '*.png' | head -1)" || exit 6
                printf '%s\n' '{"id":4,"result":{"turn":{"id":"turn1"}}}'
                printf '%s\n' '{"method":"item/reasoning/summaryTextDelta","params":{"threadId":"thread1","turnId":"turn1","itemId":"r","summaryIndex":0,"delta":"Reviewing the frame"}}'
                printf '%s\n' '{"method":"item/started","params":{"threadId":"thread1","turnId":"turn1","item":{"type":"agentMessage","id":"answer","phase":"final_answer"}}}'
                printf '%s\n' '{"method":"item/agentMessage/delta","params":{"threadId":"thread1","turnId":"turn1","itemId":"answer","delta":"{\"operations\":[{\"action\":\"create\",\"id\":\"label\",\"kind\":\"text\",\"parent\":\"root\",\"text\":\"Welcome\"}"}}'
                printf '%s\n' '{"method":"item/completed","params":{"threadId":"thread1","turnId":"turn1","item":{"type":"agentMessage","text":"{\"summary\":\"Done\",\"operations\":[{\"action\":\"create\",\"id\":\"label\",\"kind\":\"text\",\"parent\":\"root\",\"text\":\"Welcome\"}]}"}}}'
                printf '%s\n' '{"method":"turn/completed","params":{"threadId":"thread1","turn":{"id":"turn1","status":"completed"}}}' ;;
            esac
        done
        """#
        try script.write(to: fixture, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fixture.path)
        let client = CodexDesignClient(privateAccount: false, executable: fixture)
        let (account, models) = try await client.status()
        let identity = try XCTUnwrap(account)
        XCTAssertEqual(identity.plan, "business")
        XCTAssertEqual(models.first?.slug, "test-model")
        let options = try XCTUnwrap(models.first?.codexOptions)
        XCTAssertEqual(options.effort("ultra"), "low")
        XCTAssertNil(options.tier("ultrafast"))
        XCTAssertNil(options.tier(""))
        XCTAssertEqual(options.tier("priority")?.name, "Fast")
        let board = Artboard(layers: [frame])
        let target = try AssistantTarget(board: board, root: frame.id)
        var work = DesignChatWork()
        let edits = try await client.generate(identity: identity, model: try XCTUnwrap(models.first { $0.slug == "chosen-model" }).slug, effort: options.effort("high"), serviceTier: options.tier("priority")?.id, context: target.context(), history: [], prompt: "Add a label", references: [.picture(Data([1, 2, 3]), mime: "image/png")], onProgress: { work.record($0) })
        XCTAssertEqual(work.entries.map(\.text), ["Reviewing the frame"])
        let result = try edits.applied(to: board, target: target)
        XCTAssertEqual(result.layers.last?.text, "Welcome")
        XCTAssertEqual(result.layers.last?.parentID, frame.id)
    }

    func testPDFReferencesIncludeEveryPageEvenWithoutSelectableText() throws {
        let pdf = PDFDocument()
        let image = NSImage(size: CGSize(width: 32, height: 16), flipped: false) { rect in
            NSColor.purple.setFill()
            rect.fill()
            return true
        }
        for i in 0..<2 { pdf.insert(try XCTUnwrap(PDFPage(image: image)), at: i) }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setData(try XCTUnwrap(pdf.dataRepresentation()), forType: .pdf)
        let attachments = try XCTUnwrap(DesignChatAttachment.paste(from: board))
        let parts = try DesignChatAttachment.parts(attachments)
        let images = parts.compactMap { part -> Data? in
            if case .picture(let bytes, _) = part { return bytes }
            return nil
        }
        XCTAssertEqual(images.count, 2)
        XCTAssertTrue(images.allSatisfy { NSImage(data: $0)?.isValid == true })
    }

    func testSourceAndOfficeFilesKeepTheirEntireText() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let code = String(repeating: "let početak = 1\n", count: 10_000) + "// final line"
        let source = folder.appendingPathComponent("Example.swift")
        try code.write(to: source, atomically: true, encoding: .utf8)
        let word = folder.appendingPathComponent("Brief.docx")
        let document = NSAttributedString(string: "Opis dizajna")
        try document.data(from: NSRange(location: 0, length: document.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.officeOpenXML]).write(to: word)
        let parts = try DesignChatAttachment.parts(DesignChatAttachment.readFiles([source, word]))
        let strings = parts.compactMap { if case .text(let text) = $0 { return text }; return nil }
        XCTAssertTrue(strings.contains(code))
        XCTAssertTrue(strings.contains(where: { $0.contains(document.string) }))
    }

    func testClaudeReceivesSelectionAndHistoryAndReturnsEditableLayers() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let script = #"""
        #!/bin/sh
        input=$(cat)
        case "$input" in *"Previous turn"*) ;; *) exit 2 ;; esac
        case "$input" in *"Phone"*) ;; *) exit 3 ;; esac
        test "$ANTHROPIC_API_KEY" = fixture || exit 4
        case "$input" in *base64*) printf '%s\n' '{"type":"system"}' '{"type":"result","is_error":false,"result":"{\"summary\":\"Saw the reference\",\"operations\":[]}"}'; exit 0 ;; esac
        printf '%s' '{"is_error":false,"result":"{\"summary\":\"Updated\",\"operations\":[{\"action\":\"update\",\"id\":\"root\",\"fill\":\"654321\"}]}"}'
        """#
        try script.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        let board = Artboard(layers: [frame]), target = try AssistantTarget(board: board, root: frame.id)
        let result = try await ClaudeDesignClient().run(executable: file, key: "fixture", model: "sonnet",
            context: target.context(), history: [["role":"user", "content":"Previous turn"]], prompt: "Change the fill")
        let updated = try result.applied(to: board, target: target)
        XCTAssertEqual(updated.layers.first?.fillStack.first?.stops.first?.hex, "654321")
        XCTAssertEqual(updated.layers.first?.id, frame.id)
        let attached = try await ClaudeDesignClient().run(executable: file, key: "fixture", model: "sonnet",
            context: target.context(), history: [["role":"user", "content":"Previous turn"]], prompt: "Use reference",
            references: [.picture(Data([1, 2, 3]), mime: "image/png")])
        XCTAssertEqual(attached.summary, "Saw the reference")
        XCTAssertThrowsError(try ClaudeDesignClient.decode(Data(#"{"is_error":true,"result":"Authentication failed"}"#.utf8), status: 1))
    }

    func testCodexRefusesFailedTurnEvenAfterFinalMessage() throws {
        var result = CodexEditResult(turnID: "a", threadID: "t")
        let message: [String: Any] = ["method": "item/completed", "params": ["threadId": "t", "turnId": "a",
            "item": ["type": "agentMessage", "text": #"{"summary":"OK","operations":[]}"#]]]
        XCTAssertNil(try result.consume(message))
        XCTAssertThrowsError(try result.consume(["method": "turn/completed", "params": ["threadId": "t",
            "turn": ["id": "a", "status": "failed", "error": ["message": "Workspace usage limit reached"]]]])) {
            XCTAssertEqual($0.localizedDescription, "Workspace usage limit reached")
        }
    }

    @MainActor func testLoopbackRejectsWrongStateAndCompletesMatchingCallback() async throws {
        let callback = try LoginCallback()
        let result = try await callback.wait(state: "expected") { redirect in
            XCTAssertTrue(redirect.hasPrefix("http://127.0.0.1:"))
            Task {
                let session = URLSession(configuration: .ephemeral)
                _ = try? await session.data(from: URL(string: redirect + "?state=other&code=wrong")!)
                _ = try await session.data(from: URL(string: redirect + "?state=expected&code=right&client_id=test")!)
            }
            return true
        }
        XCTAssertEqual(result["code"], "right")
        XCTAssertEqual(result["client_id"], "test")
    }
}

private final class PlanProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        XCTAssertEqual(url.host, "api.openai.com")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture")
        let body: String
        if url.path == "/v1/models" {
            body = #"{"models":[{"slug":"hidden","display_name":"Hidden","visibility":"hide"},{"slug":"design-test","display_name":"Design","visibility":"list"}]}"#
        } else {
            XCTAssertEqual(url.path, "/v1/responses")
            XCTAssertEqual(request.httpMethod, "POST")
            var payload = request.httpBody ?? Data()
            if payload.isEmpty, let stream = request.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var buffer = [UInt8](repeating: 0, count: 8192)
                while stream.hasBytesAvailable {
                    let n = stream.read(&buffer, maxLength: buffer.count)
                    if n <= 0 { break }
                    payload.append(contentsOf: buffer.prefix(n))
                }
            }
            let parameters = (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any]
            XCTAssertEqual(parameters?["store"] as? Bool, false)
            XCTAssertEqual(parameters?["stream"] as? Bool, true)
            XCTAssertEqual(parameters?["model"] as? String, "design-test")
            let input = parameters?["input"] as? [[String: String]]
            if let input {
                XCTAssertTrue(input.last?["content"]?.contains("Rename this frame") == true)
            } else {
                let blocks = (parameters?["input"] as? [[String: Any]])?.last?["content"] as? [[String: String]]
                XCTAssertEqual(blocks?.last?["image_url"], "data:image/png;base64,AQID")
            }
            body = #"data: {"type":"response.output_text.delta","delta":"{\"summary\":\"Renamed\",\"operations\":[{\"action\":\"update\",\"id\":\"root\",\"name\":\"Library\"}]}"}"# + "\n\n"
                + #"data: {"type":"response.completed"}"# + "\n\n"
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

extension ChatGPTDesignTests {
    @MainActor func testSelectionAliasesRichTextAndPendingPromptScope() throws {
        var title = Layer(kind: .text, name: "Title", x: 0, y: 0, width: 360, height: 80, parentID: frame.id)
        title.readRichText(NSAttributedString(string: "Previously styled 👋 title", attributes: [.foregroundColor: NSColor.red, .font: NSFont.systemFont(ofSize: 20)]))
        let other = Layer(kind: .text, name: "Other", x: 0, y: 0, width: 150, height: 40)
        var board = Artboard(layers: [frame, title, other])
        let target = try AssistantTarget(board: board, root: frame.id)
        let alias = try XCTUnwrap(target.layerReferences[title.id])
        XCTAssertTrue(try target.context().contains(alias))
        let pending = PendingDesignPrompt(text: "Change the title", page: board.id, selection: [frame.id])
        XCTAssertTrue(pending.matches(page: board.id, layer: frame.id, documentScope: false))
        XCTAssertFalse(pending.matches(page: board.id, layer: title.id, documentScope: false))
        XCTAssertFalse(pending.matches(page: UUID(), layer: frame.id, documentScope: false))
        XCTAssertFalse(pending.matches(page: board.id, layer: nil, documentScope: true))
        board.layers[2].text = "A collaborator's edit"
        let operation = #"{"action":"update","id":"\#(alias)","text":"Ćao","fill":"112233"}"#
        let updated = try edits(operation).applied(to: board, target: target)
        XCTAssertEqual(updated.layers[1].text, "Ćao")
        XCTAssertEqual(updated.layers[1].textRuns?.first?.color, "112233")
        XCTAssertEqual(updated.layers[2], board.layers[2])
        XCTAssertThrowsError(try edits(operation + #",{"action":"update","id":"\#(other.id)","text":"outside"}"#).applied(to: board, target: target))
        XCTAssertFalse(try target.matches(updated))
    }

    @MainActor func testNotesWriterUsesSlideImagesTimeAndAtomicNotes() async throws {
        var first = frame
        first.speakerNotes = "Original"
        var second = frame
        second.id = UUID()
        second.name = "Closing"
        var hidden = second
        hidden.id = UUID()
        hidden.visible = false
        var doc = Design()
        doc.workspace = .slides
        doc.boards = [Artboard(layers: [first, hidden]), Artboard(layers: [second])]
        let request = NotesWriterRequest()
        let targets = try request.targets(in: doc)
        XCTAssertEqual(targets.map(\.root), [first.id, hidden.id, second.id])
        XCTAssertEqual(try NotesWriterRequest.wordLimits(seconds: 60, pace: 120, weights: Array(repeating: 1, count: 7)).reduce(0, +), 120)
        var calls = 0, progress: [Int] = []
        let scripts = try await NotesWriterRequest.drafts(for: targets, seconds: 60, pace: 120, style: .script, brief: "", includeImages: true, references: [], progress: { progress.append($0) }) { context, prompt, parts in
            XCTAssertTrue(context.contains("Selection scope"))
            XCTAssertTrue(prompt.contains("40 words"))
            guard case let .picture(data, mime)? = parts.first else { throw AssistantError("Missing slide image") }
            XCTAssertEqual(mime, "image/png")
            XCTAssertNotNil(NSBitmapImageRep(data: data))
            calls += 1
            return AssistantEdits(summary: calls == 1 ? String(repeating: "long ", count: 61) : "Notes \(calls)", operations: [])
        }
        XCTAssertEqual(calls, 4)
        XCTAssertEqual(progress, [1, 2, 3])
        let result = try request.applying(scripts, targets: targets, to: doc)
        XCTAssertEqual(result.boards[0].layers[0].speakerNotes, "Notes 2")
        XCTAssertEqual(result.boards[0].layers[1].speakerNotes, "Notes 3")
        XCTAssertFalse(result.boards[0].layers[1].visible)
        XCTAssertEqual(result.boards[1].layers[0].speakerNotes, "Notes 4")
        var concurrent = doc
        concurrent.boards[1].layers[0].speakerNotes = "Written by another presenter"
        XCTAssertThrowsError(try request.applying(scripts, targets: targets, to: concurrent))
        XCTAssertEqual(try NotesWriterRequest(slide: first.id).targets(in: concurrent).map(\.root), [first.id])
    }

    func testBulletsIndentWrappedLinesAndExportAsPowerPointParagraphs() throws {
        var layer = Layer(kind: .text, name: "Body", x: 0, y: 0, width: 95, height: 45)
        layer.readRichText(NSAttributedString(string: "• Existing item\nDruga stavka sa dužim tekstom", attributes: [.foregroundColor: NSColor.red]))
        layer.formatBullets(.toggle, selection: nil)
        XCTAssertEqual(layer.text, "• Existing item\n•\tDruga stavka sa dužim tekstom")
        let range = (layer.text as NSString).range(of: "Druga")
        layer.formatBullets(.indent, selection: CanvasTextSelection(layerID: layer.id, source: layer.text, range: range))
        XCTAssertEqual(layer.text, "• Existing item\n\t•\tDruga stavka sa dužim tekstom")
        let text = layer.attributedText
        let start = (layer.text as NSString).range(of: "Druga").location
        let style = try XCTUnwrap(text.attribute(.paragraphStyle, at: start, effectiveRange: nil) as? NSParagraphStyle)
        XCTAssertGreaterThan(style.headIndent, layer.fontSize * 2)
        XCTAssertEqual((text.attribute(.foregroundColor, at: start, effectiveRange: nil) as? NSColor)?.hex, NSColor.red.hex)
        let xml = PowerPointShape.xml(layer, id: 2, name: layer.name, box: layer.rect, emu: { Int($0) }, points: 1)
        XCTAssertEqual(xml.components(separatedBy: "<a:buChar").count - 1, 2)
        XCTAssertTrue(xml.contains("lvl=\"1\""))
        layer.formatBullets(.toggle, selection: nil)
        XCTAssertEqual(layer.text, "Existing item\nDruga stavka sa dužim tekstom")
    }
}

extension ChatGPTDesignTests {
    @MainActor func testInlineBulletContinuationIndentAndExit() {
        let field = CanvasTextView()
        field.string = "•\tHello"
        field.setSelectedRange(NSRange(location: field.string.utf16.count, length: 0))
        field.insertNewline(nil)
        XCTAssertEqual(field.string, "•\tHello\n•\t")
        field.insertTab(nil)
        XCTAssertEqual(field.string, "•\tHello\n\t•\t")
        field.insertBacktab(nil)
        XCTAssertEqual(field.string, "•\tHello\n•\t")
        field.insertNewline(nil)
        XCTAssertEqual(field.string, "•\tHello\n")
    }
}

extension ChatGPTDesignTests {
    @MainActor func testNotesTimingBriefAndSourceMaterial() async throws {
        let limits = try NotesWriterRequest.wordLimits(seconds: 45, pace: 140, weights: [8, 20, 8])
        XCTAssertEqual(limits.reduce(0, +), 105)
        XCTAssertGreaterThan(limits[1], limits[0])
        XCTAssertEqual(try NotesWriterRequest.wordLimits(seconds: 1, pace: 60, weights: [1]), [1])
        XCTAssertThrowsError(try NotesWriterRequest.wordLimits(seconds: 1, pace: 60, weights: [1, 1]))
        XCTAssertThrowsError(try NotesWriterRequest.wordLimits(seconds: 0, pace: 120, weights: [1]))
        XCTAssertThrowsError(try NotesWriterRequest.wordLimits(seconds: 60, pace: 0, weights: [1]))
        XCTAssertEqual(NotesWriterRequest.wordCount("• Četiri reči\n• za kraj."), 4)
        var slide = frame
        slide.speakerNotes = "Original presenter note"
        let target = try AssistantTarget(board: Artboard(layers: [slide]), root: slide.id, workspace: .slides)
        let result = try await NotesWriterRequest.drafts(for: [target], seconds: 45, pace: 140, style: .cues,
            brief: "Obrati se studentima.", includeImages: false, references: [.text("Project brief")], progress: { _ in }) { context, prompt, parts in
            XCTAssertTrue(context.contains("Original presenter note"))
            for expected in ["45 seconds", "140 words per minute", "105 words", "bullet cues", "Obrati se studentima."] {
                XCTAssertTrue(prompt.contains(expected), expected)
            }
            guard parts.count == 1, case .text("Project brief") = parts[0] else { throw AssistantError("Missing reference") }
            return AssistantEdits(summary: "• Kratka napomena.", operations: [])
        }
        XCTAssertEqual(result, ["• Kratka napomena."])
    }

    func testChatCanReviseAndClearNotesOnlyOnSlidesInScope() throws {
        var slide = frame
        slide.speakerNotes = "Original."
        let nested = Layer(kind: .frame, name: "Column", x: 10, y: 10, width: 200, height: 20, parentID: slide.id)
        let page = Artboard(layers: [slide, nested])
        let target = try AssistantTarget(board: page, root: slide.id, workspace: .slides)
        let change = try edits(#"{"action":"update","id":"root","speakerNotes":"New script."}"#)
        var expected = page
        expected.layers[0].speakerNotes = "New script."
        XCTAssertEqual(try change.applied(to: page, target: target), expected)
        XCTAssertThrowsError(try change.applied(to: page, target: AssistantTarget(board: page, root: nested.id, workspace: .slides)))
        XCTAssertThrowsError(try change.applied(to: page, target: AssistantTarget(board: page, root: slide.id, workspace: .design)))
        let clear = try edits(#"{"action":"update","id":"root","speakerNotes":""}"#)
        XCTAssertNil(try clear.applied(to: page, target: target).layers[0].speakerNotes)
    }
}
