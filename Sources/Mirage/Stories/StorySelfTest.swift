import Foundation

/// `Mirage --selftest story` checks the story engine without a model: the shared contracts load, the narrator and
/// scribe parsers read what small models actually write, and a turn goes through validation, automation, canon and
/// projection. `--selftest story <repo> "<premise>" [turns] [--keep]` then plays real turns on an installed model.
enum StorySelfTest {
    @MainActor
    static func run(_ args: [String]) async -> Int32 {
        var failures = 0
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            print("\(ok ? "ok  " : "FAIL") \(name)\(detail.isEmpty ? "" : " · \(detail)")")
            if !ok { failures += 1 }
        }

        // 1. The pinned StoryBlocks contracts are in the bundle and evaluate.
        do { _ = try StoryContractRuntime.makeContext(); check("contracts load", true, StoryContractRuntime.resources.joined(separator: ", ")) }
        catch { check("contracts load", false, error.localizedDescription) }

        // 2. Narrator parsing: numbered list, header variants, fences, THE END, partial streams.
        let clean = StoryTurn.parseNarration("You step onto the pier.\n\nThe gulls scatter.\n\nCHOICES:\n1. Inspect the pier\n2. Ask the fisherman for directions\n3. Turn back toward town")
        check("narration: plain", clean.text == "You step onto the pier.\n\nThe gulls scatter." && clean.choices.count == 3 && !clean.ended, "\(clean.choices)")
        let headerless = StoryTurn.parseNarration("Rain again.\n\n**What do you do?**\n- Run for the awning\n- Stand in it\n")
        check("narration: bullets, bold header", headerless.text == "Rain again." && headerless.choices == ["Run for the awning", "Stand in it"])
        let fenced = StoryTurn.parseNarration("```\nThe door opens.\n\nChoices:\n1) **Go in**\n2) Wait outside\n```")
        check("narration: fenced, bold choice", fenced.text == "The door opens." && fenced.choices == ["Go in", "Wait outside"], "\(fenced.choices)")
        let ended = StoryTurn.parseNarration("You close the book.\n\nTHE END")
        check("narration: ending", ended.text == "You close the book." && ended.ended && ended.choices.isEmpty)
        let partial = StoryTurn.parseNarration("The lamp flickers. You hear\n\nCHOI")
        check("narration: partial stream keeps prose", partial.text.hasPrefix("The lamp flickers.") && partial.choices.isEmpty)
        let thinking = StoryTurn.parseNarration("<think>plan the scene</think>\nYou wake.\n\nCHOICES:\n1. Sit up\n2. Lie still")
        check("narration: leaked thinking stripped", thinking.text == "You wake." && thinking.choices.count == 2)
        let quoted = StoryTurn.parseNarration("She waits.\n\nCHOICES:\n1. \"Come with me,\" you say. \"I can get you something dry.\"\n2. \"Stay here.\"\n3. (Offer to turn your back and step out.)\n4. " + String(repeating: "Walk slowly ", count: 30))
        check("narration: quoted and long choices", quoted.choices.count == 4 && quoted.choices[0] == "\"Come with me,\" you say. \"I can get you something dry.\"" && quoted.choices[1] == "Stay here." && quoted.choices[2] == "Offer to turn your back and step out." && quoted.choices[3].hasSuffix("Walk…") && quoted.choices[3].count <= 201, "\(quoted.choices)")
        let noList = StoryTurn.parseNarration("Just prose, no choices at all.")
        check("narration: no choices", noList.text == "Just prose, no choices at all." && noList.choices.isEmpty)

        // 3. Scribe parsing: fences, prose around the object, truncation, loose types.
        let record = StoryTurn.parseRecord("Here you go:\n```json\n{\"summary\":\"You met Mara on the pier.\",\"location\":\"Harbor pier\",\"present\":[\"Mara\"],\"newPeople\":[{\"name\":\"Mara\",\"look\":\"grey coat, salt-stiff hair\"}],\"inventory\":[{\"item\":\"brass key\",\"op\":\"add\"}],\"bonds\":[{\"character\":\"Mara\",\"delta\":2}],\"facts\":[\"Mara promised to wait until dawn.\"],\"image\":\"A pier in fog\",\"choices\":[\"Follow Mara\",\"Stay\"]}\n```")
        check("record: fenced with preamble", record?.summary == "You met Mara on the pier." && record?.newPeople.first?.name == "Mara" && record?.inventory.first?.item == "brass key" && record?.bonds.first?.delta == 2 && record?.choices.count == 2)
        let truncated = StoryTurn.parseRecord("{\"summary\":\"The bridge gave way under the cart\",\"location\":\"Ravine road\",\"present\":[\"Tomas\"")
        check("record: truncated object repaired", truncated?.summary == "The bridge gave way under the cart", "\(truncated?.summary ?? "nil")")
        let loose = StoryTurn.parseRecord("{\"summary\":\"Quiet night.\",\"inventory\":[\"rope\"],\"bonds\":[{\"name\":\"Ilse\",\"delta\":\"-3\"}],\"present\":\"Ilse\"}")
        check("record: loose types", loose?.inventory.first?.item == "rope" && loose?.bonds.first?.delta == -3 && loose?.present == ["Ilse"])

        // 4. A full turn through the engine, twice, with a bond change that depends on the first scene's cast.
        let now = Date().timeIntervalSince1970 * 1_000
        var document = StoryDocument(title: "Pier", tone: "Mystery", facts: StoryFacts(title: "Pier", protagonist: "You", goal: "Find the lamplighter", tone: "Mystery", targetScenes: 0),
                                     opening: "Find the lamplighter before the fog lifts.", seed: "pier", createdAt: now, updatedAt: now,
                                     extensions: ["localInferenceIllustrates": .bool(false)])
        do { document = try StoryEditHistory.start(document, id: "test") } catch { check("edit history start", false, error.localizedDescription) }
        func commit(_ narration: StoryTurn.Narration, _ record: StoryTurn.Record?, action: String?) -> Bool {
            let state = try? StoryMechanics.project(document: document)
            var scene = StoryTurn.makeScene(narration: narration, record: record, document: document, state: state)
            do { scene = try StoryMechanics.validateGeneratedScene(scene, document: document) } catch { print("     validate: \(error.localizedDescription)"); return false }
            let undo = StoryTurnUndo(document: document)
            if let action, !document.scenes.isEmpty { document.scenes[document.scenes.count - 1].chosen = action }
            do {
                let settled = try StoryAutomation.prepare(scene, document: document)
                var committed = try StoryCanonLedger.commit(settled, to: &document)
                try undo.attach(to: &committed)
                committed.requestId = UUID().uuidString
                document.scenes.append(committed)
                document.draft = false
                return true
            } catch { print("     commit: \(error.localizedDescription)"); return false }
        }
        check("turn 1 commits", commit(clean, record, action: nil))
        let state1 = try? StoryMechanics.project(document: document)
        check("turn 1 state", state1?.locationName == "Harbor pier" && state1?.inventory.map(\.item) == ["brass key"] && (state1?.relationships["Mara"] ?? 0) > 30 && state1?.bible.contains { $0.kind == "promise" } == true,
              "location=\(state1?.locationName ?? "") inventory=\(state1?.inventory.map(\.item) ?? []) Mara=\(state1?.relationships["Mara"] ?? -1) bible=\(state1?.bible.count ?? 0)")
        var second = StoryTurn.Record()
        second.summary = "Mara led you to the lamp room and took the key back."
        second.location = "Lamp room"
        second.present = ["Mara"]
        second.inventory = [("brass key", false)]
        second.bonds = [("Mara", -1), ("Nobody Known", 3)]
        let turn2 = StoryTurn.parseNarration("Mara climbs ahead of you.\n\nCHOICES:\n1. Follow\n2. Call out")
        check("turn 2 commits", commit(turn2, second, action: "Follow Mara"))
        let state2 = try? StoryMechanics.project(document: document)
        check("turn 2 state", state2?.locationName == "Lamp room" && state2?.inventory.isEmpty == true && state2?.relationships["Nobody Known"] == nil && (state2?.relationships["Mara"] ?? 0) < (state1?.relationships["Mara"] ?? 0),
              "location=\(state2?.locationName ?? "") inventory=\(state2?.inventory.count ?? -1) Mara=\(state2?.relationships["Mara"] ?? -1) unknown=\(state2?.relationships["Nobody Known"] == nil)")
        check("undo restores", {
            var copy = document
            let removed = copy.scenes.removeLast()
            guard (try? StoryTurnUndo.restore(from: removed, in: &copy)) == true else { return false }
            let state = try? StoryMechanics.project(document: copy)
            return state?.locationName == "Harbor pier" && copy.scenes.last?.chosen == nil
        }())

        // 5. The prompt fits the budget and keeps the right layers.
        let tight = StoryMemory.narratorUser(document: document, state: state2, action: "Follow", budget: .init(contextTokens: 2200, replyTokens: 1100))
        let roomy = StoryMemory.narratorUser(document: document, state: state2, action: "Follow", budget: .init(contextTokens: 16384, replyTokens: 1100))
        check("prompt: tight budget drops layers", StoryMemory.tokens(tight) <= 1500 && tight.contains("MEMORY") && tight.contains("NOW") && tight.contains("PLAYER ACTION"), "\(StoryMemory.tokens(tight)) tokens")
        check("prompt: roomy budget keeps lorebook and chronicle", roomy.contains("LOREBOOK") && roomy.contains("CHRONICLE") && roomy.contains("LAST SCENE") && roomy.contains("Mara"), "\(StoryMemory.tokens(roomy)) tokens")
        check("prompt: lorebook triggers on names in play", StoryMemory.lorebook(document: document, state: state2, action: "Follow Mara").contains("Mara"))
        check("prompt: now block reads state", StoryMemory.nowBlock(document: document, state: state2).contains("Lamp room"))

        // 6. Wardrobe: the scribe's outfits reach the state, survive omission and departure, and come back.
        let worn = StoryTurn.parseRecord("{\"summary\":\"x\",\"youWearing\":\"oilskin coat, boots\",\"newPeople\":[{\"name\":\"Jo\",\"look\":\"tall\",\"wearing\":\"apron\"}],\"wearing\":[{\"name\":\"Mara\",\"wearing\":\"red sweater\"},{\"name\":\"Ilse\",\"wearing\":\"unchanged\"},{\"name\":\"Tomas\",\"wearing\":{\"coat\":\"wet\"}}]}")
        check("record: wardrobe fields", worn?.youWearing == "oilskin coat, boots" && worn?.outfits.map(\.name) == ["Jo", "Mara"] && worn?.outfits.last?.wearing == "red sweater",
              "\(worn?.outfits.map { "\($0.name)=\($0.wearing)" } ?? [])")
        var borrow = StoryTurn.Record()
        borrow.summary = "Mara put on your harbor-watch uniform to pass the guard."
        borrow.location = "Lamp room"
        borrow.present = ["Mara"]
        borrow.youWearing = "shirtsleeves and wet trousers"
        borrow.outfits = [("Mara", "your blue harbor-watch uniform, sleeves rolled"), ("Nobody Known", "a cape")]
        check("turn 3 commits", commit(StoryTurn.parseNarration("You hand Mara your uniform jacket and she buttons it up.\n\nCHOICES:\n1. Follow\n2. Wait"), borrow, action: "Give her the uniform"))
        let state3 = try? StoryMechanics.project(document: document)
        let now3 = StoryMemory.nowBlock(document: document, state: state3)
        check("wardrobe: changes recorded", now3.contains("Mara wears: your blue harbor-watch uniform") && now3.contains("You wear: shirtsleeves") && state3?.characters["Nobody Known"] == nil, now3.replacingOccurrences(of: "\n", with: " | "))
        var leave = StoryTurn.Record()
        leave.summary = "Mara went down the stairs alone."
        leave.location = "Lamp room"
        check("turn 4 commits", commit(StoryTurn.parseNarration("Mara goes down the stairs. You are alone with the lamp.\n\nCHOICES:\n1. Call after her\n2. Wait"), leave, action: "Let her go"))
        let state4 = try? StoryMechanics.project(document: document)
        let now4 = StoryMemory.nowBlock(document: document, state: state4)
        check("departure leaves NOW", !now4.contains("With you") && !now4.contains("Mara") && now4.contains("You wear: shirtsleeves"), now4.replacingOccurrences(of: "\n", with: " | "))
        check("departed outfit kept for the scribe and lorebook",
              StoryMemory.scribeUser(narration: "Mara is back.", document: document, state: state4, action: nil).contains("Mara wears: your blue")
              && StoryMemory.lorebook(document: document, state: state4, action: "Call after Mara").contains("last seen wearing your blue"))
        var back = StoryTurn.Record()
        back.summary = "Mara came back up the stairs."
        back.present = ["Mara"]
        check("turn 5 commits", commit(StoryTurn.parseNarration("Mara climbs back up, breathing hard.\n\nCHOICES:\n1. Ask\n2. Wait"), back, action: "Call after her"))
        let state5 = try? StoryMechanics.project(document: document)
        check("wardrobe survives an omitted turn", StoryMemory.nowBlock(document: document, state: state5).contains("Mara wears: your blue harbor-watch uniform"))
        check("image prompt uses the replayed outfit", StoryTurn.imagePrompt(scene: document.scenes[2], document: document).contains("uniform")
              && !StoryTurn.imagePrompt(scene: document.scenes[0], document: document).contains("uniform"))

        // 7. The controller over a temporary library: rename survives undo, a failed save keeps the picture,
        //    an empty premise creates and deletes nothing, and a story undone to zero scenes can be reopened.
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("mirage-story-selftest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path); try? FileManager.default.removeItem(at: root) }
        let library = StoryLibrary(root: root)
        do {
            try library.save(document)
            let png = root.deletingLastPathComponent().appendingPathComponent("mirage-story-selftest-\(UUID().uuidString).png")
            try Data([0x89, 0x50, 0x4E, 0x47, 0, 0, 0, 0]).write(to: png)
            var illustrated = document
            illustrated.scenes[illustrated.scenes.count - 1].image = try library.adoptImage(at: png, storyID: document.id, sceneID: "last")
            try? FileManager.default.removeItem(at: png)
            try library.save(illustrated)
            let controller = StoryController(library: library)
            controller.select(document.id)
            let picture = controller.selected.flatMap { controller.imageURL(for: $0.scenes[$0.scenes.count - 1], in: $0) }
            try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: root.path)
            controller.undo()
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
            check("failed undo save keeps the picture", picture.map { FileManager.default.fileExists(atPath: $0.path) } == true
                  && controller.selected?.scenes.count == 5 && controller.problem != nil)
            controller.rename(document.id, to: "Lighthouse")
            controller.undo()
            let reloaded = library.list().first { $0.id == document.id }
            check("rename survives undo", controller.selected?.title == "Lighthouse" && reloaded?.title == "Lighthouse" && controller.selected?.scenes.count == 4,
                  "\(controller.selected?.title ?? "nil") / \(reloaded?.title ?? "nil")")
            check("undone picture removed after the save", picture.map { !FileManager.default.fileExists(atPath: $0.path) } == true)
            controller.setup = StorySetup(title: "Nothing", premise: "   ")
            check("empty premise creates nothing", controller.begin() == nil && library.list().count == 1 && controller.selectedID == document.id)
            while controller.selected?.scenes.isEmpty == false, controller.canUndo { controller.undo() }
            check("zero-scene story can write its opening", controller.selected?.scenes.isEmpty == true && controller.canWriteOpening && library.list().first?.title == "Lighthouse")
        } catch { check("controller library", false, error.localizedDescription) }

        print(failures == 0 ? "story engine: all checks passed" : "story engine: \(failures) check(s) failed")
        guard args.count >= 2 else { return failures == 0 ? 0 : 1 }
        return await live(repo: args[0], premise: args[1], turns: args.count > 2 ? Int(args[2]) ?? 2 : 2, keep: args.contains("--keep")) == 0 && failures == 0 ? 0 : 1
    }

    /// Plays real turns on an installed model through the same controller the window uses.
    @MainActor
    private static func live(repo: String, premise: String, turns: Int, keep: Bool) async -> Int32 {
        await EngineManager.shared.refresh()
        await ModelStore.shared.refresh()
        guard let model = ModelStore.shared.model(repo), model.profile.isChat else { print("chat model not installed: \(repo)"); return 1 }
        AppSettings.shared.storyTextRepo = repo
        let controller = StoryController.shared
        controller.setup = StorySetup(title: "Self-test", premise: premise, tone: "Adventure")
        print("narrator: \(model.title) · context \(Int(AppSettings.shared.chatContext)) · thinking \(AppSettings.shared.chatThinking)")
        let started = Date()
        // Clean up only a story this run created, never whatever happened to be selected before.
        guard let id = controller.begin() else { print("no story created: \(controller.problem ?? "empty premise")"); return 1 }
        defer { if !keep { controller.delete(id) } else { print("kept story \(id)") } }
        for turn in 1...max(1, turns) {
            while controller.isBusy { try? await Task.sleep(nanoseconds: 300_000_000) }
            guard let document = controller.selected, let scene = document.scenes.last, document.scenes.count == turn else {
                print("turn \(turn) failed: \(controller.problem ?? "no scene")"); return 1
            }
            print("\n— scene \(turn) (\(Format.duration(Date().timeIntervalSince(started)))) —\n\(scene.narration)\n")
            for (i, choice) in scene.choices.enumerated() { print("  \(i + 1). \(choice.text)") }
            print("  summary: \(scene.summary ?? "")")
            for row in controller.stateRows(for: document) { print("  \(row.0): \(row.1)") }
            if scene.isEnding || turn == turns { break }
            guard let first = scene.choices.first else { print("no choices"); return 1 }
            controller.choose(first.text)
        }
        ChatEngine.shared.unload(reason: nil)
        return 0
    }
}
