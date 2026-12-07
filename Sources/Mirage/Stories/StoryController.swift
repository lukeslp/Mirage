import Foundation
import AppKit

/// Drives the Stories tab: the saved library, the selected story, and one turn at a time.
///
/// A turn is two model calls on the loaded chat model. The narrator writes the scene as prose and streams it into
/// `streaming`; the scribe then reads the finished prose and records what changed as JSON. The engine validates the
/// record, applies it, and saves the scene with an undo snapshot. Illustrations go through Mirage's generation queue
/// on request, which unloads the chat model first, so they are never made in the middle of a turn.
@Observable @MainActor
final class StoryController {
    static let shared = StoryController()

    enum Phase: Equatable { case idle, loading, writing, recording, chaptering }

    private(set) var documents: [StoryDocument] = []
    var selectedID: String?
    var setup = StorySetup()
    var showSetup = false
    var customAction = ""
    private(set) var phase: Phase = .idle
    private(set) var streaming = ""
    private(set) var problem: String?
    private(set) var illustratingSceneID: String?
    private(set) var illustrationJob: GenerationJob?
    /// The action behind the last failed or stopped turn, so Retry can send it again.
    private(set) var retryAction: String??
    private var task: Task<Void, Never>?
    private var illustrationTask: Task<Void, Never>?
    private let library: StoryLibrary

    /// The window uses `shared`; the self-test builds one over a temporary library.
    init(library: StoryLibrary? = nil) {
        self.library = library ?? .shared
        documents = self.library.list()
        selectedID = documents.first?.id
    }

    // MARK: Library

    var selected: StoryDocument? { documents.first { $0.id == selectedID } }
    var isBusy: Bool { phase != .idle }
    var canUndo: Bool { !isBusy && illustratingSceneID == nil && (selected?.scenes.isEmpty == false) }
    var canRetry: Bool { !isBusy && retryAction != nil && selected != nil }
    /// A saved story with no scenes yet: the opening was stopped, undone, refused or never started.
    var canWriteOpening: Bool { !isBusy && illustratingSceneID == nil && selected?.scenes.isEmpty == true }

    func select(_ id: String) {
        guard !isBusy else { return }
        selectedID = id
        problem = nil
        retryAction = nil
    }

    func delete(_ id: String) {
        guard !isBusy else { return }
        try? library.delete(id: id)
        documents.removeAll { $0.id == id }
        if selectedID == id { selectedID = documents.first?.id }
    }

    func rename(_ id: String, to title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = documents.firstIndex(where: { $0.id == id }) else { return }
        documents[index].title = trimmed
        documents[index].facts.title = trimmed
        try? library.save(documents[index])
    }

    /// Saves the new story and asks for its opening scene. Returns the new story's ID, or nil when none was made.
    @discardableResult
    func begin() -> String? {
        let title = setup.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let premise = setup.premise.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !premise.isEmpty, !isBusy else { return nil }
        let now = Date().timeIntervalSince1970 * 1_000
        let tone = setup.resolvedTone
        var document = StoryDocument(
            title: title.isEmpty ? String(premise.prefix(48)) : title,
            tone: tone,
            facts: StoryFacts(title: title, protagonist: "You", goal: premise, tone: tone,
                              protagonistLook: setup.you.trimmingCharacters(in: .whitespacesAndNewlines), artStyle: setup.artStyle,
                              explicitness: setup.explicit ? StorySetup.explicitness : "", targetScenes: 0),
            opening: premise, seed: premise, createdAt: now, updatedAt: now,
            extensions: ["localInferenceIllustrates": .bool(setup.illustrate)]
        )
        do { document = try StoryEditHistory.start(document, id: UUID().uuidString); try library.save(document) }
        catch { problem = error.localizedDescription; return nil }
        documents.insert(document, at: 0)
        selectedID = document.id
        showSetup = false
        setup = StorySetup()
        generate(action: nil)
        return document.id
    }

    // MARK: Models

    var narratorModel: InstalledModel? {
        let models = ModelStore.shared.chatModels
        let wanted = AppSettings.shared.storyTextRepo.isEmpty ? AppSettings.shared.lastChatRepo : AppSettings.shared.storyTextRepo
        return models.first { $0.repo == wanted } ?? models.first
    }

    var imageModel: InstalledModel? {
        let models = ModelStore.shared.generators.filter { $0.kind == .image && $0.profile.imageInput != .required }
        return models.first { $0.repo == AppSettings.shared.storyImageRepo } ?? models.first { $0.repo == AppSettings.shared.lastModelRepo } ?? models.first
    }

    // MARK: Turns

    func choose(_ choice: String) { generate(action: choice) }

    func submitCustomAction() {
        let text = customAction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        customAction = ""
        generate(action: text)
    }

    func retry() {
        guard let action = retryAction else { return }
        generate(action: action)
    }

    func stop() { task?.cancel() }

    func writeOpening() {
        guard canWriteOpening else { return }
        generate(action: nil)
    }

    private func generate(action: String?) {
        guard !isBusy, illustratingSceneID == nil, let document = selected, let model = narratorModel else {
            if narratorModel == nil { problem = "Install a chat model under Models › Chat to narrate stories." }
            return
        }
        retryAction = .some(action)
        if JobQueue.shared.current != nil { problem = "An image or video is generating. Try again when it finishes."; return }
        if ChatController.shared.isBusy { problem = "Chat is still replying. Try again when it finishes."; return }
        problem = nil
        streaming = ""
        phase = .loading
        let settings = AppSettings.shared
        task = Task { @MainActor in
            // Illustration waits for the turn to finish: the image queue unloads the narrator first.
            var illustrateAfter: String?
            defer {
                task = nil; phase = .idle; streaming = ""
                if let illustrateAfter { illustrate(sceneID: illustrateAfter) }
            }
            guard await ChatEngine.shared.load(model, remember: false) else {
                if case .failed(let message) = ChatEngine.shared.state { problem = message }
                return
            }
            let state = try? StoryMechanics.project(document: document)
            let budget = StoryMemory.Budget(contextTokens: Int(settings.chatContext), replyTokens: StoryMemory.narratorReplyTokens)
            let system = StoryMemory.narratorSystem(document: document)
            let user = StoryMemory.narratorUser(document: document, state: state, action: action, budget: budget)

            phase = .writing
            var raw = ""
            var options = ChatOptions.current
            options.maxTokens = StoryMemory.narratorReplyTokens + (options.thinking ? 1500 : 0)
            options.temperature = settings.storyCreativity
            options.repetitionPenalty = max(options.repetitionPenalty, 1.05)
            var lastFlush = Date.distantPast
            // A reasoning model can spend its whole budget thinking and write no scene. Then it gets one more go
            // with thinking off, which is what the scribe and chapter passes always use.
            for attempt in 0..<2 {
                raw = ""
                var thought = false
                do {
                    for try await piece in ChatEngine.shared.reply(to: [ChatMessage(role: "user", text: user)], system: system, options: options) {
                        if Task.isCancelled { break }
                        raw += piece.text
                        if !piece.thinking.isEmpty { thought = true }
                        if Date().timeIntervalSince(lastFlush) > 0.08 { streaming = StoryTurn.parseNarration(raw).text; lastFlush = Date() }
                    }
                } catch {
                    if !Task.isCancelled { problem = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription }
                    return
                }
                if Task.isCancelled { return }
                guard attempt == 0, options.thinking || thought, StoryTurn.parseNarration(raw).text.count < 40 else { break }
                options.thinking = false
                options.maxTokens = StoryMemory.narratorReplyTokens
                streaming = ""
            }
            var narration = StoryTurn.parseNarration(raw)
            guard narration.text.count >= 40 else { problem = "The model wrote no scene. Try again, or pick another model."; return }
            if narration.ended && StoryAutomation.mode(document) == "sandbox" { narration.ended = false }
            streaming = narration.text

            phase = .recording
            var record: StoryTurn.Record?
            var scribeOptions = ChatOptions.current
            scribeOptions.thinking = false
            scribeOptions.temperature = 0.2
            scribeOptions.topP = 0.9
            scribeOptions.maxTokens = StoryMemory.scribeReplyTokens
            do {
                var reply = ""
                let prompt = StoryMemory.scribeUser(narration: narration.text, document: document, state: state, action: action)
                for try await piece in ChatEngine.shared.reply(to: [ChatMessage(role: "user", text: prompt)], system: StoryMemory.scribeSystem, options: scribeOptions) {
                    if Task.isCancelled { break }
                    reply += piece.text
                }
                record = StoryTurn.parseRecord(reply)
            } catch { record = nil }      // the scene still commits; it just has a shorter memory
            if Task.isCancelled { return }
            if narration.choices.count < 2, !narration.ended {
                let fallback = record?.choices.filter { $0.count >= 3 } ?? []
                narration.choices = Array((narration.choices + fallback).prefix(4))
            }
            if narration.choices.count < 2, !narration.ended {
                narration.choices = ["Press on", "Wait and watch", "Turn back"]
            }
            if record?.summary.isEmpty ?? true {
                var fallback = record ?? StoryTurn.Record()
                fallback.summary = String(narration.text.split(separator: "\n").first ?? "").trimmingCharacters(in: .whitespaces)
                record = fallback
            }

            var scene = StoryTurn.makeScene(narration: narration, record: record, document: document, state: state)
            do { scene = try StoryMechanics.validateGeneratedScene(scene, document: document) }
            catch {
                // Keep the prose and the summary; drop every change the engine would not accept.
                var bare = StoryScene(narration: scene.narration, imagePrompt: scene.imagePrompt, choices: scene.choices, isEnding: scene.isEnding, summary: scene.summary)
                bare.extensions["mechanicsVersion"] = .number(2)
                scene = (try? StoryMechanics.validateGeneratedScene(bare, document: document)) ?? bare
            }
            guard let committed = commit(scene: scene, action: action, storyID: document.id) else { return }
            retryAction = nil
            let perStory = StoryMechanics.boolean(document.extensions["localInferenceIllustrates"])
            if settings.storyIllustrateEachScene || perStory, imageModel != nil { illustrateAfter = committed }
            await foldChapterIfDue(storyID: document.id, model: model)
        }
    }

    private func commit(scene: StoryScene, action: String?, storyID: String) -> String? {
        guard let index = documents.firstIndex(where: { $0.id == storyID }) else { return nil }
        var candidate = documents[index]
        let undo = StoryTurnUndo(document: candidate)
        if let action, !candidate.scenes.isEmpty { candidate.scenes[candidate.scenes.count - 1].chosen = action }
        var committed: StoryScene
        do {
            let settled = try StoryAutomation.prepare(scene, document: candidate)
            committed = try StoryCanonLedger.commit(settled, to: &candidate)
            try undo.attach(to: &committed)
        } catch {
            // The engine's automation rejected the record; keep the prose alone so the turn is not lost.
            var bare = StoryScene(narration: scene.narration, imagePrompt: scene.imagePrompt, choices: scene.choices, isEnding: scene.isEnding, summary: scene.summary)
            bare.extensions["mechanicsVersion"] = .number(2)
            committed = bare
            try? undo.attach(to: &committed)
        }
        let sceneID = UUID().uuidString
        committed.requestId = sceneID
        candidate.scenes.append(committed)
        candidate.draft = false
        candidate.updatedAt = Date().timeIntervalSince1970 * 1_000
        do { try library.save(candidate) } catch { problem = error.localizedDescription; return nil }
        documents[index] = candidate
        documents.sort { $0.updatedAt > $1.updatedAt }
        return sceneID
    }

    /// Folds the oldest eight un-chaptered scene summaries into one chapter paragraph, so a long story keeps its
    /// whole shape in a few hundred tokens. Runs on the model that just narrated, after the scene is safe on disk.
    private func foldChapterIfDue(storyID: String, model: InstalledModel) async {
        guard let index = documents.firstIndex(where: { $0.id == storyID }), let candidate = StoryMemory.chapterCandidate(documents[index]) else { return }
        phase = .chaptering
        var options = ChatOptions.current
        options.thinking = false; options.temperature = 0.3; options.maxTokens = 400
        var reply = ""
        do {
            for try await piece in ChatEngine.shared.reply(to: [ChatMessage(role: "user", text: "SUMMARIES:\n\(candidate.text)\n\nWrite the chapter paragraph now.")],
                                                           system: StoryMemory.chapterSystem(), options: options) {
                if Task.isCancelled { return }
                reply += piece.text
            }
        } catch { return }
        let chapter = StoryTurn.stripThinking(reply).trimmingCharacters(in: .whitespacesAndNewlines)
        guard chapter.count >= 40, let fresh = documents.firstIndex(where: { $0.id == storyID }) else { return }
        StoryMemory.record(chapter: chapter, through: candidate.through, in: &documents[fresh])
        try? library.save(documents[fresh])
    }

    func undo() {
        guard canUndo, let index = documents.firstIndex(where: { $0.id == selectedID }) else { return }
        var candidate = documents[index]
        let removed = candidate.scenes.removeLast()
        let undoneAction = candidate.scenes.last?.chosen
        do {
            if try !StoryTurnUndo.restore(from: removed, in: &candidate) {
                StoryCanonLedger.undo(removed, in: &candidate)
                if !candidate.scenes.isEmpty { candidate.scenes[candidate.scenes.count - 1].chosen = nil }
            }
            candidate = try StoryEditHistory.trim(candidate, through: candidate.scenes.count)
        } catch { problem = "The saved turn's undo record could not be read. The story is unchanged."; return }
        // Trimming replays the starting setup; a rename since then is the reader's, not the history's.
        candidate.title = documents[index].title
        candidate.facts.title = documents[index].facts.title
        // A chapter that covered the removed scene is stale; drop it and let it be refolded.
        if StoryMemory.chapteredCount(candidate) > candidate.scenes.count { candidate.extensions.removeValue(forKey: StoryMemory.chronicleField) }
        candidate.updatedAt = Date().timeIntervalSince1970 * 1_000
        do { try library.save(candidate) } catch { problem = error.localizedDescription; return }
        // The picture goes only once the saved story no longer points at it.
        if let image = removed.image { library.removeImage(path: image, storyID: candidate.id) }
        documents[index] = candidate
        retryAction = candidate.scenes.isEmpty ? .some(nil) : .some(undoneAction)
        problem = nil
    }

    // MARK: Illustration

    func illustrate(sceneID: String) {
        guard illustratingSceneID == nil, !isBusy, let document = selected, let model = imageModel,
              let scene = document.scenes.first(where: { $0.requestId == sceneID }) else { return }
        var params = GenerationParams()
        params.repo = model.repo
        params.modelTitle = model.title
        params.kind = .image
        params.prompt = StoryTurn.imagePrompt(scene: scene, document: document)
        if model.profile.supportsNegative { params.negativePrompt = "text, captions, watermark, logo, duplicate people" }
        params.width = AppSettings.shared.storyImageWidth
        params.height = AppSettings.shared.storyImageHeight
        params.steps = model.profile.defaultSteps
        params.guidance = model.profile.defaultGuidance
        params.randomSeed = true
        let plan = MemoryPlanner.plan(footprint: model.footprint, profile: model.profile, width: params.width, height: params.height, frames: 1,
                                      auto: AppSettings.shared.autoMemory, memoryLimitGB: AppSettings.shared.memoryLimitGB)
        params.lowMemory = plan.lowMemory
        params.cacheLimitGB = plan.cacheLimitGB
        params.vaeTiling = plan.vaeTiling
        let job = JobQueue.shared.enqueue(params, model: model)
        illustratingSceneID = sceneID
        illustrationJob = job
        let storyID = document.id
        illustrationTask = Task { @MainActor in
            defer { illustratingSceneID = nil; illustrationJob = nil; illustrationTask = nil }
            while job.state.isActive {
                try? await Task.sleep(nanoseconds: 400_000_000)
                if Task.isCancelled { JobQueue.shared.cancel(job); return }
            }
            guard job.state == .finished, let output = job.output,
                  let index = documents.firstIndex(where: { $0.id == storyID }),
                  let sceneIndex = documents[index].scenes.firstIndex(where: { $0.requestId == sceneID }) else {
                if case .failed(let message) = job.state { problem = message }
                return
            }
            let path: String
            do { path = try library.adoptImage(at: output, storyID: storyID, sceneID: sceneID) }
            catch { problem = error.localizedDescription; return }
            var candidate = documents[index]
            let old = candidate.scenes[sceneIndex].image
            candidate.scenes[sceneIndex].image = path
            do { try library.save(candidate) } catch {
                // Keep the old picture and reference; drop the new copy nothing points at.
                library.removeImage(path: path, storyID: storyID)
                problem = error.localizedDescription
                return
            }
            documents[index] = candidate
            if let old, old != path { library.removeImage(path: old, storyID: storyID) }
        }
    }

    func cancelIllustration() { illustrationTask?.cancel() }

    func imageURL(for scene: StoryScene, in document: StoryDocument) -> URL? {
        library.imageURL(for: scene.image, storyID: document.id)
    }

    /// The current state as short rows for the Now panel.
    func stateRows(for document: StoryDocument) -> [(String, String)] {
        guard let state = try? StoryMechanics.project(document: document) else { return [] }
        var rows: [(String, String)] = []
        if !state.locationName.isEmpty { rows.append(("Where", state.locationName + (state.timeOfDay.isEmpty ? "" : ", \(state.timeOfDay)"))) }
        let present = state.characters.values.filter { StoryMechanics.boolean($0["present"]) }.compactMap { StoryMechanics.string($0["name"]) }
        if !present.isEmpty { rows.append(("With you", present.joined(separator: ", "))) }
        for line in StoryMemory.wardrobe(state: state, everyone: false) {
            guard let split = line.range(of: ": ") else { continue }
            rows.append((String(line[..<split.lowerBound]).replacingOccurrences(of: " wears", with: ", wearing").replacingOccurrences(of: "You wear", with: "You're wearing"),
                         String(line[split.upperBound...])))
        }
        if !state.inventory.isEmpty { rows.append(("Carrying", state.inventory.map(\.item).joined(separator: ", "))) }
        for name in state.relationshipOrder { if let bond = state.relationships[name] { rows.append((name, StoryMemory.bondWords(bond))) } }
        for entry in state.bible where entry.status == "active" && !entry.legacy { rows.append((entry.kind.capitalized, entry.text)) }
        let chapters = StoryMemory.chapters(document)
        if !chapters.isEmpty { rows.append(("Chapters", "\(chapters.count) folded, \(document.scenes.count - StoryMemory.chapteredCount(document)) recent scenes kept verbatim")) }
        return rows
    }
}

/// What the setup sheet collects before the first scene.
struct StorySetup: Equatable {
    static let tones = ["Adventure", "Mystery", "Wonder", "Suspense", "Comedy", "Romance", "Horror"]
    static let explicitness = "Explicit: adult and sexual content, graphic detail, and strong language are welcome; any sexual content involves consenting adults."
    var title = ""
    var premise = ""
    var tone = "Adventure"
    var customTone = ""
    var you = ""
    var artStyle = ""
    var explicit = false
    var illustrate = false
    var resolvedTone: String { customTone.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? tone }
}

extension StoryTurn {
    static func imagePrompt(scene: StoryScene, document: StoryDocument) -> String {
        var parts: [String] = []
        if let brief = scene.imagePrompt.nilIfEmpty { parts.append(brief) }
        else { parts.append(String(scene.narration.prefix(300))) }
        if let location = StoryMechanics.string(scene.extensions["locationName"])?.nilIfEmpty { parts.append(location) }
        // Clothing as it stood at the end of this scene, replayed, not as the cast was first described.
        if let index = document.scenes.firstIndex(where: { $0.requestId == scene.requestId }),
           let state = try? StoryMechanics.project(document: document, throughSceneCount: index + 1) {
            let people = state.characters.values.filter { StoryMechanics.boolean($0["present"]) }.compactMap { row -> String? in
                guard let name = StoryMechanics.string(row["name"])?.nilIfEmpty else { return nil }
                let look = StoryMechanics.string(row["look"])?.nilIfEmpty.map { StoryMemory.clip($0, 100) }
                let wearing = StoryMechanics.string(row["wearing"])?.nilIfEmpty.map { "wearing " + StoryMemory.clip($0, 120) }
                let detail = [look, wearing].compactMap { $0 }.joined(separator: ", ")
                return detail.isEmpty ? nil : "\(name): \(detail)"
            }.sorted()
            if !people.isEmpty { parts.append(people.prefix(4).joined(separator: "; ")) }
            if let mine = StoryMechanics.string(state.you["wearing"])?.nilIfEmpty { parts.append("the viewer wears \(StoryMemory.clip(mine, 100))") }
        }
        parts.append("seen through the protagonist's own eyes, first-person point of view")
        if let style = document.facts.artStyle.nilIfEmpty { parts.append(style) } else { parts.append("cinematic illustration") }
        parts.append("no text, no captions, no watermark")
        return parts.joined(separator: ". ")
    }
}
