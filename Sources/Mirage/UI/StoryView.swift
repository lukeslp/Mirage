import SwiftUI

/// The Stories tab: a library on the left, the story itself on the right. Mirrors the Chat tab's shape so the two
/// feel like one app: glass sidebar, rounded cards, one gradient, chips for choices, an input bar for your own action.
struct StoryView: View {
    @Environment(AppState.self) private var app
    @State private var controller = StoryController.shared
    @State private var models = ModelStore.shared

    var body: some View {
        HStack(spacing: 14) {
            StorySidebar()
                .frame(width: 284)
                .glassPanel()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(14)
        .navigationTitle("Mirage")
        .sheet(isPresented: Bindable(controller).showSetup) { StorySetupSheet() }
    }

    @ViewBuilder
    private var content: some View {
        if models.chatModels.isEmpty {
            VStack(spacing: 14) {
                Image(systemName: "book.pages").font(.system(size: 50, weight: .light)).mirageGradient()
                Text("Stories need a chat model").font(.title2.weight(.semibold))
                Text("A language model narrates; you choose what happens. Stories run on the same unlocked models as Chat, entirely on this Mac.")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 440)
                Button("Get a Chat Model", systemImage: "arrow.down.circle") { app.modelsTab = .chat; app.section = .models }
                    .buttonStyle(.miragePrimaryLarge)
            }
            .padding(40)
            .glassPanel(cornerRadius: 34)
        } else if let document = controller.selected {
            StoryReader(document: document)
        } else {
            VStack(spacing: 14) {
                Image(systemName: "book.pages").font(.system(size: 50, weight: .light)).mirageGradient()
                Text("Begin a story").font(.title2.weight(.semibold))
                Text("Give it a premise and a tone. The narrator writes the opening; every scene ends with choices, and you can always write your own.")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 440)
                Button("New Story", systemImage: "plus") { controller.setup = StorySetup(); controller.showSetup = true }
                    .buttonStyle(.miragePrimaryLarge)
            }
            .padding(40)
            .glassPanel(cornerRadius: 34)
        }
    }
}

// MARK: - Sidebar

struct StorySidebar: View {
    @State private var controller = StoryController.shared
    @State private var models = ModelStore.shared
    @State private var settings = AppSettings.shared
    @State private var engine = ChatEngine.shared
    @State private var showSettings = false

    var body: some View {
        @Bindable var settings = settings
        VStack(alignment: .leading, spacing: 0) {
            Button {
                controller.setup = StorySetup()
                controller.showSetup = true
            } label: {
                Label("New Story", systemImage: "plus").frame(maxWidth: .infinity)
            }
            .buttonStyle(.miragePrimary)
            .disabled(controller.isBusy)
            .padding(14)

            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(controller.documents) { document in
                        StoryRow(document: document, selected: document.id == controller.selectedID)
                    }
                }
                .padding(.horizontal, 8)
                .animation(.snappy(duration: 0.25), value: controller.documents.map(\.id))
            }
            .scrollIndicators(.never)

            VStack(alignment: .leading, spacing: 10) {
                Divider()
                modelSection
                DisclosureGroup(isExpanded: $showSettings) {
                    VStack(alignment: .leading, spacing: 10) {
                        LabeledSlider(title: "Creativity", value: $settings.storyCreativity, range: 0.3...1.3, step: 0.05,
                                      display: String(format: "%.2f", settings.storyCreativity))
                            .help("Sampling temperature for the narrator. The scribe that keeps the record always runs cold.")
                        SwitchRow(title: "Illustrate every scene", isOn: $settings.storyIllustrateEachScene).font(.callout)
                            .help("Queue a picture after each scene. The chat model unloads for every picture and reloads for the next scene, so turns take longer.")
                        HStack {
                            Text("Picture size").font(.callout)
                            Spacer()
                            Picker("", selection: Binding(get: { "\(settings.storyImageWidth)×\(settings.storyImageHeight)" },
                                                          set: { v in let p = v.split(separator: "×").compactMap { Int($0) }; if p.count == 2 { settings.storyImageWidth = p[0]; settings.storyImageHeight = p[1] } })) {
                                ForEach(["1024×768", "1024×1024", "768×1024", "1280×720"], id: \.self) { Text($0).tag($0) }
                            }
                            .labelsHidden().frame(width: 120)
                        }
                        Text("Context length and reasoning follow the Chat settings.").font(.caption).foregroundStyle(.tertiary)
                    }
                    .padding(.top, 8)
                } label: {
                    SectionLabel("Settings")
                }
            }
            .padding(14)
        }
    }

    @ViewBuilder
    private var modelSection: some View {
        let narrator = controller.narratorModel
        let artist = controller.imageModel
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel("Narrator")
            Menu {
                ForEach(models.chatModels) { m in
                    Button("\(m.title) · \(Format.bytes(m.sizeBytes))") {
                        if settings.storyTextRepo != m.repo { settings.storyTextRepo = m.repo }
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "brain").mirageGradient()
                    Text(narrator?.title ?? "Choose").lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Image(systemName: "chevron.up.chevron.down").imageScale(.small).foregroundStyle(.secondary)
                }
                .padding(9).contentShape(Rectangle())
            }
            .menuStyle(.button).buttonStyle(.plain)
            .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .disabled(controller.isBusy)
            HStack(spacing: 6) {
                Circle().fill(engine.isReady ? .green : .secondary.opacity(0.4)).frame(width: 7, height: 7)
                Text(engine.isReady ? "Loaded · \(Format.gb(engine.memoryGB))" : "Loads when the story needs it").font(.caption).foregroundStyle(.secondary)
            }
            SectionLabel("Illustrator")
            let artists = models.generators.filter { $0.kind == .image && $0.profile.imageInput != .required }
            if artists.isEmpty {
                Text("No image model installed. Scenes stay unillustrated.").font(.caption).foregroundStyle(.secondary)
            } else {
                Menu {
                    ForEach(artists) { m in
                        Button("\(m.title) · \(Format.bytes(m.sizeBytes))") { settings.storyImageRepo = m.repo }
                    }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "paintbrush.pointed").mirageGradient()
                        Text(artist?.title ?? "Choose").lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Image(systemName: "chevron.up.chevron.down").imageScale(.small).foregroundStyle(.secondary)
                    }
                    .padding(9).contentShape(Rectangle())
                }
                .menuStyle(.button).buttonStyle(.plain)
                .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            }
        }
    }
}

struct StoryRow: View {
    let document: StoryDocument
    let selected: Bool
    @State private var controller = StoryController.shared
    @State private var renaming = false
    @State private var title = ""

    var body: some View {
        Button { controller.select(document.id) } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(document.title).lineLimit(1).fontWeight(selected ? .semibold : .regular)
                Text("\(document.tone) · \(document.scenes.count) scene\(document.scenes.count == 1 ? "" : "s")")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(selected ? AnyShapeStyle(.primary.opacity(0.1)) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Rename…") { title = document.title; renaming = true }
            Button("Delete", role: .destructive) { controller.delete(document.id) }
        }
        .alert("Rename Story", isPresented: $renaming) {
            TextField("Title", text: $title)
            Button("Rename") { controller.rename(document.id, to: title) }
            Button("Cancel", role: .cancel) {}
        }
    }
}

// MARK: - Reader

struct StoryReader: View {
    let document: StoryDocument
    @State private var controller = StoryController.shared
    @State private var engine = ChatEngine.shared
    @State private var showNow = false
    @FocusState private var inputFocused: Bool

    private var latest: StoryScene? { document.scenes.last }

    var body: some View {
        VStack(spacing: 12) {
            header
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        ForEach(Array(document.scenes.enumerated()), id: \.element.requestId) { index, scene in
                            SceneCard(document: document, scene: scene, number: index + 1, isLatest: index == document.scenes.count - 1)
                                .id(scene.requestId ?? "\(index)")
                        }
                        if controller.isBusy { streamingCard }
                        if controller.canWriteOpening, !(controller.problem != nil && controller.canRetry) { openingCard }
                        if let problem = controller.problem {
                            HStack(spacing: 10) {
                                Label(problem, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.orange)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer()
                                if controller.canRetry { Button("Try Again") { controller.retry() }.buttonStyle(.softSmall) }
                            }
                            .padding(12)
                            .background(.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    .padding(.horizontal, 6).padding(.vertical, 8)
                    .frame(maxWidth: 820)
                    .frame(maxWidth: .infinity)
                }
                .scrollIndicators(.never)
                .onChange(of: controller.streaming.count) { proxy.scrollTo("bottom", anchor: .bottom) }
                .onChange(of: document.scenes.count) { withAnimation(.snappy) { proxy.scrollTo("bottom", anchor: .bottom) } }
                .onChange(of: document.id) { proxy.scrollTo("bottom", anchor: .bottom) }
                .onAppear { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            if let notice = engine.notice, controller.problem == nil {
                Label(notice, systemImage: "info.circle").font(.caption).foregroundStyle(.secondary).padding(.horizontal, 6)
            }
            if latest?.isEnding == true {
                Text("The End").font(.title3.weight(.semibold)).mirageGradient().padding(.vertical, 6)
            } else {
                inputBar
            }
        }
        .animation(.snappy(duration: 0.25), value: controller.problem)
        .animation(.snappy(duration: 0.25), value: controller.phase)
    }

    private var header: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(document.title).font(.headline).lineLimit(1)
                Text(document.tone).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if controller.isBusy {
                Button("Stop", systemImage: "stop.fill") { controller.stop() }.buttonStyle(.softSmall)
            }
            if controller.illustratingSceneID != nil {
                HStack(spacing: 6) {
                    ProgressView(value: controller.illustrationJob?.fraction ?? 0).progressViewStyle(.circular).controlSize(.small)
                    Text(controller.illustrationJob?.status ?? "Illustrating").font(.caption).foregroundStyle(.secondary)
                    Button("Cancel", systemImage: "xmark") { controller.cancelIllustration() }.buttonStyle(IconButtonStyle(size: 22))
                }
            }
            Button("Undo Turn", systemImage: "arrow.uturn.backward") { controller.undo() }
                .buttonStyle(.softSmall).disabled(!controller.canUndo).help("Remove the last scene and its changes")
            Button("Now", systemImage: "list.bullet.rectangle") { showNow.toggle() }
                .buttonStyle(.softSmall).help("What the story currently remembers")
                .popover(isPresented: $showNow, arrowEdge: .bottom) { NowPanel(document: document) }
        }
        .padding(.horizontal, 6)
    }

    private var streamingCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(phaseText).font(.caption.weight(.medium)).foregroundStyle(.secondary)
            }
            if !controller.streaming.isEmpty {
                Text(controller.streaming).lineSpacing(3).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .transition(.opacity)
    }

    /// A saved story with no scenes: offered whenever nothing else is running, so a stopped, undone or
    /// interrupted opening is never stranded.
    private var openingCard: some View {
        HStack(spacing: 12) {
            Text("This story has no scenes yet.").font(.callout).foregroundStyle(.secondary)
            Spacer()
            Button("Write the Opening", systemImage: "text.book.closed") { controller.writeOpening() }
                .buttonStyle(.softSmall)
        }
        .padding(.horizontal, 16).padding(.vertical, 13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var phaseText: String {
        switch controller.phase {
        case .idle: return ""
        case .loading: return engine.isReady ? "Preparing" : "Loading the narrator"
        case .writing: return document.scenes.isEmpty ? "Writing the opening" : "Writing the next scene"
        case .recording: return "Recording what changed"
        case .chaptering: return "Folding earlier scenes into a chapter"
        }
    }

    private var inputBar: some View {
        HStack(alignment: .bottom, spacing: 10) {
            TextField(document.scenes.isEmpty ? (controller.isBusy ? "Waiting for the opening…" : "Write the opening to begin") : "Or do something else…", text: Bindable(controller).customAction, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...4)
                .focused($inputFocused)
                .onSubmit { controller.submitCustomAction() }
                .disabled(controller.isBusy || document.scenes.isEmpty)
                .padding(.vertical, 6)
            Button("Send", systemImage: "arrow.up") { controller.submitCustomAction() }
                .buttonStyle(IconButtonStyle(size: 34, tinted: true))
                .disabled(controller.isBusy || controller.customAction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .help("Take this action (Return)")
        }
        .padding(.leading, 18).padding(.trailing, 8).padding(.vertical, 8)
        .glassPanel(cornerRadius: 24)
    }
}

struct SceneCard: View {
    let document: StoryDocument
    let scene: StoryScene
    let number: Int
    let isLatest: Bool
    @Environment(AppState.self) private var app
    @State private var controller = StoryController.shared
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let url = controller.imageURL(for: scene, in: document) {
                Button {
                    if let item = AppState.importedItem(path: url.path) { app.lightbox = item }
                } label: {
                    Thumbnail(url: url, side: 1200)
                        .frame(maxWidth: .infinity).frame(height: 300)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
            }
            Text(scene.narration).lineSpacing(3).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            if isLatest, !scene.isEnding {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(scene.choices.enumerated()), id: \.offset) { index, choice in
                        Button {
                            controller.choose(choice.text)
                        } label: {
                            HStack(alignment: .top, spacing: 10) {
                                Text("\(index + 1)").font(.caption.weight(.bold)).monospacedDigit().foregroundStyle(.white)
                                    .frame(width: 20, height: 20).background(Brand.gradient, in: Circle())
                                Text(choice.text).frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(controller.isBusy || controller.illustratingSceneID != nil)
                        .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: [])
                    }
                }
                .padding(.top, 4)
            } else if let chosen = scene.chosen {
                Label(chosen, systemImage: "arrow.turn.down.right").font(.callout).foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                Text("Scene \(number)").font(.caption2).foregroundStyle(.tertiary)
                if isLatest, controller.imageModel != nil, controller.illustratingSceneID == nil, !controller.isBusy {
                    Button(scene.image == nil ? "Illustrate" : "Illustrate Again", systemImage: "paintbrush.pointed") {
                        if let id = scene.requestId { controller.illustrate(sceneID: id) }
                    }
                    .buttonStyle(IconButtonStyle(size: 22)).help("Make a picture of this scene with the illustrator model")
                }
                if let summary = scene.summary, !summary.isEmpty {
                    Text(summary).font(.caption2).foregroundStyle(.tertiary).lineLimit(1).help(summary)
                }
            }
            .opacity(hovering || isLatest ? 1 : 0)
        }
        .padding(.horizontal, 16).padding(.vertical, 13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.primary.opacity(isLatest ? 0.07 : 0.04), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: hovering)
    }
}

/// What the story currently remembers: the same facts the narrator is told.
struct NowPanel: View {
    let document: StoryDocument
    @State private var controller = StoryController.shared

    var body: some View {
        let rows = controller.stateRows(for: document)
        VStack(alignment: .leading, spacing: 10) {
            Text("What the story remembers").font(.headline)
            if rows.isEmpty {
                Text("Nothing recorded yet.").font(.callout).foregroundStyle(.secondary)
            } else {
                ScrollView {
                    Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                        ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                            GridRow {
                                Text(row.0).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                                Text(row.1).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .font(.callout)
                }
                .frame(maxHeight: 360)
            }
            Text("The narrator sees these rows, the recent chronicle, and lorebook entries for whoever is in play.")
                .font(.caption).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(width: 380)
    }
}

// MARK: - Setup

struct StorySetupSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var controller = StoryController.shared
    @FocusState private var premiseFocused: Bool

    var body: some View {
        @Bindable var controller = controller
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) {
                Image(systemName: "book.pages").mirageGradient()
                Text("New Story").font(.title2.weight(.semibold))
                Spacer()
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Premise").font(.callout.weight(.medium))
                TextEditor(text: $controller.setup.premise)
                    .font(.body).scrollContentBackground(.hidden).padding(8)
                    .frame(height: 96)
                    .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .focused($premiseFocused)
                Text("Where you are and what is about to happen. The narrator opens from here; you steer from then on.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Tone").font(.callout.weight(.medium))
                FlowChips(options: StorySetup.tones, selection: $controller.setup.tone)
                TextField("Or describe your own tone", text: $controller.setup.customTone).textFieldStyle(.roundedBorder)
            }
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Title (optional)").font(.callout.weight(.medium))
                    TextField("Taken from the premise if empty", text: $controller.setup.title).textFieldStyle(.roundedBorder)
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("You (optional)").font(.callout.weight(.medium))
                    TextField("How the protagonist looks or who they are", text: $controller.setup.you).textFieldStyle(.roundedBorder)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Art style for illustrations (optional)").font(.callout.weight(.medium))
                TextField("e.g. ink wash, 35mm film still, painterly", text: $controller.setup.artStyle).textFieldStyle(.roundedBorder)
            }
            HStack(spacing: 18) {
                Toggle("Illustrate every scene", isOn: $controller.setup.illustrate).disabled(controller.imageModel == nil)
                Toggle("Adult content", isOn: $controller.setup.explicit)
                    .help("Lets the narrator write explicit adult material. Only models without built-in refusals follow it.")
                Spacer()
            }
            .font(.callout)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(.soft).keyboardShortcut(.cancelAction)
                Button("Begin", systemImage: "play.fill") { controller.begin() }
                    .buttonStyle(.miragePrimary)
                    .disabled(controller.setup.premise.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || controller.narratorModel == nil)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 560)
        .onAppear { premiseFocused = true }
    }
}

/// Selectable chips that wrap onto new lines.
struct FlowChips: View {
    let options: [String]
    @Binding var selection: String

    var body: some View {
        let rows = stride(from: 0, to: options.count, by: 4).map { Array(options[$0..<min($0 + 4, options.count)]) }
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: 6) {
                    ForEach(row, id: \.self) { option in
                        Button(option) { withAnimation(.snappy(duration: 0.2)) { selection = option } }
                            .buttonStyle(ChipButtonStyle(selected: selection == option))
                    }
                }
            }
        }
    }
}
