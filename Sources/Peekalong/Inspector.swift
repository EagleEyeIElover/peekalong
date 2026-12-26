import PeekalongCore
import PeekalongMedia
import SwiftUI

/// Settings beside the preview. Selecting something in the timeline opens its tab.
struct Inspector: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        VStack(spacing: 0) {
            Picker("Settings", selection: $model.tab) { ForEach(EditorModel.Tab.allCases, id: \.self) { Text($0.rawValue.capitalized) } }
                .pickerStyle(.segmented).labelsHidden().padding(14)
            if model.tab == .captions { CaptionSettings(model: model) } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        switch model.tab {
                        case .clip: clip
                        case .zoom: zoom
                        case .look: look
                        case .captions: EmptyView()
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14).padding(.bottom, 14)
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var style: Style { model.recording.project.style }
    private func bind<V>(_ path: WritableKeyPath<Style, V>) -> Binding<V> {
        Binding(get: { model.recording.project.style[keyPath: path] }, set: { model.set(path, $0) })
    }

    // MARK: Clip

    @ViewBuilder private var clip: some View {
        if let c = model.selectedClip {
            Text("\(c.length, specifier: "%.1f") seconds").font(.headline)
            Row("Speed") {
                Picker("Speed", selection: Binding(get: { c.speed }, set: model.setSpeed)) {
                    ForEach(Clip.speeds, id: \.self) { Text("\($0.formatted())×") }
                }.labelsHidden().fixedSize()
            }
            Row("Mute") { Toggle("Mute", isOn: Binding(get: { c.isMuted }, set: model.setMuted)).labelsHidden().toggleStyle(.switch) }
            Divider()
            HStack {
                Button("Duplicate") { model.duplicate() }.help("Duplicate (⌘D)")
                Button("Cut") { model.cutClip() }.disabled(!model.canDelete).help("Cut (⌘X)")
            }
            VStack(alignment: .leading, spacing: 8) {
                Button("Trim Start to Playhead") { model.trimToPlayhead(start: true) }.help("Drop everything before the playhead in this clip ( [ )")
                Button("Trim End to Playhead") { model.trimToPlayhead(start: false) }.help("Drop everything after the playhead in this clip ( ] )")
            }
        } else {
            Text("Click a clip in the timeline to change it.").foregroundStyle(.secondary)
        }
        VStack(alignment: .leading, spacing: 6) {
            Text("To remove a part, split before and after it, then press Delete.")
            Text("Drag a clip's edge to trim it, or its middle to move it.")
        }
        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Zoom

    @ViewBuilder private var zoom: some View {
        if let z = model.selectedZoom {
            Text("Selected zoom").font(.headline)
            Amount("Amount", String(format: "%.1f×", z.scale), Binding(get: { z.scale }, set: model.setScale), EditorModel.scales)
            Row("Look at") {
                Picker("Look at", selection: Binding(get: { z.point != nil }, set: model.setFixed)) {
                    Text("Cursor").tag(false)
                    Text("Fixed spot").tag(true)
                }.labelsHidden().fixedSize()
            }
            if z.point != nil { Text("Click the preview to choose the spot.").font(.callout).foregroundStyle(.secondary) }
            if style.showcase != .off {
                Row("Showcase") {
                    Toggle("Showcase", isOn: Binding(get: { z.showcase != false }, set: model.setInShowcase)).labelsHidden().toggleStyle(.switch)
                }
            }
            Divider()
        }
        Row("Automatic zoom") {
            Picker("Automatic zoom", selection: Binding(get: { model.recording.project.strength }, set: model.setStrength)) {
                ForEach(ZoomStrength.allCases, id: \.self) { Text($0.label) }
            }.labelsHidden().fixedSize()
        }
        Divider()
        Text("Showcase").font(.headline)
        Text("While zoomed in, keep the subject clear and soften everything around it.")
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        Picker("Showcase", selection: bind(\.showcase)) { ForEach(Showcase.allCases, id: \.self) { Text($0.rawValue.capitalized) } }
            .pickerStyle(.segmented).labelsHidden()
        if style.showcase != .off {
            Amount("Clear area", "\(Int((style.showcaseSize * 100).rounded()))%", bind(\.showcaseSize), Style.showcaseSizes)
        }
    }

    // MARK: Look

    @ViewBuilder private var look: some View {
        Row("Frame") {
            Picker("Frame", selection: bind(\.frame)) { ForEach(FrameStyle.allCases, id: \.self) { Text($0.rawValue.capitalized) } }.labelsHidden().fixedSize()
        }
        if style.frame != .none {
            VStack(alignment: .leading, spacing: 6) {
                Text("Backdrop")
                HStack(spacing: 6) {
                    ForEach(Backdrop.allCases, id: \.self) { b in
                        Choice(name: "\(b.rawValue.capitalized) backdrop", selected: b == style.backdrop) { model.set(\.backdrop, b) } label: { Swatch(backdrop: b) }
                    }
                }
            }
        }
        Divider()
        VStack(alignment: .leading, spacing: 6) {
            Text("Cursor")
            HStack(spacing: 6) {
                ForEach(CursorStyle.allCases, id: \.self) { c in
                    Choice(name: "\(c.rawValue.capitalized) cursor", selected: c == style.cursor) { model.set(\.cursor, c) } label: { CursorIcon(style: c) }
                }
            }
        }
        Amount("Cursor size", String(format: "%.1f×", style.cursorSize), bind(\.cursorSize), Style.cursorSizes).disabled(style.cursor == .hidden)
    }
}

/// A name on the left and its control on the right.
private struct Row<Control: View>: View {
    var name: String
    @ViewBuilder var control: Control
    init(_ name: String, @ViewBuilder control: () -> Control) { self.name = name; self.control = control() }
    var body: some View { HStack { Text(name).accessibilityHidden(true); Spacer(); control } }
}

private struct Amount: View {
    var name: String, shown: String, range: ClosedRange<Double>
    @Binding var value: Double
    init(_ name: String, _ shown: String, _ value: Binding<Double>, _ range: ClosedRange<Double>) {
        self.name = name; self.shown = shown; _value = value; self.range = range
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack { Text(name); Spacer(); Text(shown).monospacedDigit().foregroundStyle(.secondary) }.accessibilityHidden(true)
            Slider(value: $value, in: range) { Text(name) }.labelsHidden().accessibilityLabel(name).accessibilityValue(shown)
        }
    }
}

private struct Choice<Label: View>: View {
    var name: String, selected: Bool, pick: () -> Void
    @ViewBuilder var label: Label
    var body: some View {
        Button(action: pick) {
            label.frame(minWidth: 24, minHeight: 24).padding(3)
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.brand, lineWidth: selected ? 2 : 0))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(name)
        .accessibilityLabel(name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct CaptionSettings: View {
    @ObservedObject var model: EditorModel
    @AppStorage("captionLanguage") private var language = Locale.current.identifier
    @State private var languages: [Locale] = []

    private var look: CaptionLook { model.recording.project.style.captions }
    private func bind<V>(_ path: WritableKeyPath<Style, V>) -> Binding<V> {
        Binding(get: { model.recording.project.style[keyPath: path] }, set: { model.set(path, $0) })
    }
    private var isWorking: Bool { if case .working = model.transcription { true } else { false } }

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if model.captions.isEmpty {
                        Text("Peekalong listens to the recording and writes captions, all on this Mac.")
                            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    } else {
                        Row("Show captions") {
                            Toggle("Show captions", isOn: Binding(get: { model.recording.project.hidesCaptions != true }, set: model.setShowsCaptions))
                                .labelsHidden().toggleStyle(.switch)
                        }
                        options
                        Divider()
                    }
                    create
                    if !model.captions.isEmpty {
                        Divider()
                        Text("Words").font(.headline)
                        ForEach(model.captions) { CaptionRow(model: model, caption: $0).id($0.id) }
                    }
                }
                .padding(.horizontal, 14).padding(.bottom, 14)
            }
            .onChange(of: model.selection) { if let c = model.selectedCaption { withAnimation { scroll.scrollTo(c.id, anchor: .center) } } }
        }
        .task {
            languages = await Transcriber.languages()
            // Region variants differ in name only, so settle on one that exists.
            if !languages.contains(where: { $0.identifier == language }) {
                let wanted = Locale(identifier: language)
                language = (languages.first { $0.language.languageCode == wanted.language.languageCode && $0.region == wanted.region }
                    ?? languages.first { $0.language.languageCode == wanted.language.languageCode })?.identifier ?? language
            }
        }
    }

    @ViewBuilder private var create: some View {
        Row("Language") {
            Picker("Language", selection: $language) {
                ForEach(languages, id: \.identifier) { Text(Transcriber.name($0)).tag($0.identifier) }
                if !languages.contains(where: { $0.identifier == language }) { Text(Transcriber.name(Locale(identifier: language))).tag(language) }
            }.labelsHidden().frame(maxWidth: 170).disabled(isWorking)
        }
        if case .working(let p) = model.transcription {
            HStack {
                if p > 0 { ProgressView(value: p) } else { ProgressView().controlSize(.small); Text("Listening").foregroundStyle(.secondary); Spacer() }
                Button("Cancel") { model.cancelTranscription() }
            }
        } else if model.captions.isEmpty {
            Button("Create Captions") { model.transcribe(Locale(identifier: language)) }.buttonStyle(.borderedProminent)
        } else {
            Button("Create Again") { model.transcribe(Locale(identifier: language)) }.help("Replaces the words below. You can undo it.")
        }
        if case .failed(let why) = model.transcription { Text(why).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
    }

    @ViewBuilder private var options: some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
            ForEach(CaptionStyle.allCases, id: \.self) { s in
                Choice(name: "\(s.rawValue.capitalized) style", selected: s == look.style) { model.set(\.captions.style, s) } label: {
                    Sample(style: s).frame(maxWidth: .infinity).frame(height: 44)
                        .background(Color(white: 0.55), in: RoundedRectangle(cornerRadius: 6))
                }
            }
        }
        Row("Animation") {
            Picker("Animation", selection: bind(\.captions.animation)) { ForEach(CaptionAnimation.allCases, id: \.self) { Text($0.label) } }.labelsHidden().fixedSize()
        }
        Row("Position") {
            Picker("Position", selection: bind(\.captions.position)) { ForEach(CaptionPosition.allCases, id: \.self) { Text($0.rawValue.capitalized) } }.labelsHidden().fixedSize()
        }
        Amount("Size", String(format: "%.1f×", look.size), bind(\.captions.size), CaptionLook.sizes)
    }
}

private extension CaptionAnimation {
    var label: String {
        switch self {
        case .highlight: "Highlight words"
        case .pop: "Pop in words"
        case .type: "Typewriter"
        default: rawValue.capitalized
        }
    }
}

/// A caption style drawn by the same code as the video.
private struct Sample: View {
    var style: CaptionStyle
    private static let pictures: [CaptionStyle: CGImage] = Dictionary(uniqueKeysWithValues: CaptionStyle.allCases.compactMap { s in
        var look = CaptionLook()
        look.style = s
        look.animation = .none
        return CaptionArt.strip(Caption(words: [Word(s.rawValue.capitalized, start: 0, end: 1)]), at: 0.5, look: look, canvas: CGSize(width: 800, height: 700)).map { (s, $0) }
    })
    var body: some View { if let p = Self.pictures[style] { Image(decorative: p, scale: 2).interpolation(.high) } }
}

private struct CaptionRow: View {
    var model: EditorModel
    var caption: Caption
    @State private var draft = ""
    @State private var before: Caption?
    @FocusState private var focused: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Button(clock(caption.start)) { model.select(.caption(caption.id)); model.goTo(caption) }
                .buttonStyle(.plain).monospacedDigit().font(.callout).foregroundStyle(.secondary).help("Go to this caption")
            TextField("Caption", text: $draft, axis: .vertical).textFieldStyle(.plain).focused($focused)
                .onSubmit { focused = false }
            Button { model.deleteCaption(caption.id) } label: { Image(systemName: "xmark") }
                .buttonStyle(.plain).foregroundStyle(.secondary).help("Delete this caption").accessibilityLabel("Delete caption")
        }
        .padding(8)
        .background(.primary.opacity(model.selection == .caption(caption.id) ? 0.12 : 0.04), in: RoundedRectangle(cornerRadius: 7))
        .onAppear { draft = caption.text }
        .onChange(of: caption.text) { if !focused { draft = caption.text } }
        .onChange(of: focused) {
            before = focused ? caption : nil
            if focused { model.goTo(caption) } else { draft = caption.text }
        }
        .onChange(of: draft) { if focused { model.setCaption(before ?? caption, text: draft) } }
    }
}
