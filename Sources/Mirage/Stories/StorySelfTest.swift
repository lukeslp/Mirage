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
        controller.begin()
        guard let id = controller.selectedID else { print("no story created"); return 1 }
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
