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
    private let library = StoryLibrary.shared

    private init() {
        documents = library.list()
        selectedID = documents.first?.id
    }

    // MARK: Library

    var selected: StoryDocument? { documents.first { $0.id == selectedID } }
    var isBusy: Bool { phase != .idle }
    var canUndo: Bool { !isBusy && illustratingSceneID == nil && (selected?.scenes.isEmpty == false) }
    var canRetry: Bool { !isBusy && retryAction != nil && selected != nil }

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

    /// Saves the new story and asks for its opening scene.
    func begin() {
        let title = setup.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let premise = setup.premise.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !premise.isEmpty, !isBusy else { return }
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
        catch { problem = error.localizedDescription; return }
        documents.insert(document, at: 0)
        selectedID = document.id
        showSetup = false
        setup = StorySetup()
        generate(action: nil)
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

    private func generate(action: String?) {
        guard !isBusy, illustratingSceneID == nil, let document = selected, let model = narratorModel else {
            if narratorModel == nil { problem = "Install a chat model under Models › Chat to narrate stories." }
            return
        }
        if JobQueue.shared.current != nil { problem = "A generation is running. The story continues once it finishes."; return }
        problem = nil
        retryAction = .some(action)
        streaming = ""
        phase = .loading
        let settings = AppSettings.shared
        task = Task { @MainActor in
            defer { task = nil; phase = .idle; streaming = "" }
            guard await ChatEngine.shared.load(model) else {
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
            do {
                for try await piece in ChatEngine.shared.reply(to: [ChatMessage(role: "user", text: user)], system: system, options: options) {
                    if Task.isCancelled { break }
                    raw += piece.text
                    if Date().timeIntervalSince(lastFlush) > 0.08 { streaming = StoryTurn.parseNarration(raw).text; lastFlush = Date() }
                }
            } catch {
                if !Task.isCancelled { problem = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription }
                return
            }
            if Task.isCancelled { return }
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
            if settings.storyIllustrateEachScene, imageModel != nil { illustrate(sceneID: committed) }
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
        // A chapter that covered the removed scene is stale; drop it and let it be refolded.
        if StoryMemory.chapteredCount(candidate) > candidate.scenes.count { candidate.extensions.removeValue(forKey: StoryMemory.chronicleField) }
        if let image = removed.image { library.removeImage(path: image, storyID: candidate.id) }
        candidate.updatedAt = Date().timeIntervalSince1970 * 1_000
        do { try library.save(candidate) } catch { problem = error.localizedDescription; return }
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
            do {
                let path = try library.adoptImage(at: output, storyID: storyID, sceneID: sceneID)
                if let old = documents[index].scenes[sceneIndex].image { library.removeImage(path: old, storyID: storyID) }
                documents[index].scenes[sceneIndex].image = path
                try library.save(documents[index])
            } catch { problem = error.localizedDescription }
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
        parts.append("seen through the protagonist's own eyes, first-person point of view")
        if let style = document.facts.artStyle.nilIfEmpty { parts.append(style) } else { parts.append("cinematic illustration") }
        parts.append("no text, no captions, no watermark")
        return parts.joined(separator: ". ")
    }
}
