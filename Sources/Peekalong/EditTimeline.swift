import PeekalongCore
import PeekalongMedia
import SwiftUI

/// The finished video laid out left to right: a ruler, the clips, then the zooms and captions beneath them.
struct EditTimeline: View {
    @ObservedObject var model: EditorModel
    var playhead: Playhead
    var magnification: Double

    private enum Part { case body, start, end }
    private struct Drag { var clip: Clip; var part: Part; var moved = 0.0 }
    @State private var drag: Drag?
    @State private var zoomDrag: ZoomSegment?
    /// Turns false however a drag finishes, even if it is interrupted.
    @GestureState private var isHeld = false
    /// Held still during a drag, so the timeline doesn't rescale under the pointer. It only shrinks if it runs out of room.
    @State private var heldScale: Double?

    private let ruler = 20.0, strip = 56.0, lane = 24.0, gap = 6.0, space = "timeline"
    private var hasCaptions: Bool { !model.captions.isEmpty }
    private var height: Double { ruler + strip + lane + 2 * gap + (hasCaptions ? lane + gap : 0) }

    var body: some View {
        GeometryReader { g in
            let map = model.map, fit = g.size.width / model.span * magnification, perSecond = min(heldScale ?? fit, g.size.width / max(map.duration, 0.1) * magnification)
            let width = max(g.size.width, map.duration * perSecond)
            ScrollViewReader { scroll in
                ScrollView(.horizontal, showsIndicators: magnification > 1) {
                    VStack(alignment: .leading, spacing: gap) {
                        VStack(alignment: .leading, spacing: 0) {
                            marks(perSecond, width)
                            clips(map, perSecond, width)
                        }
                        zooms(map, perSecond, width)
                        if hasCaptions { captions(map, perSecond, width) }
                    }
                    .frame(width: width, alignment: .leading)
                    .overlay(alignment: .topLeading) {
                        Needle(playhead: playhead, perSecond: perSecond, width: width, height: height, follows: magnification > 1 && model.isPlaying, scroll: scroll)
                    }
                    .coordinateSpace(name: space)
                }
                .onChange(of: magnification) { scroll.scrollTo(Needle.id, anchor: .center) }
            }
        }
        .frame(height: height + (magnification > 1 ? 12 : 0))
        .onChange(of: isHeld) { if !isHeld { finish() } }
    }

    // MARK: Ruler

    private func marks(_ perSecond: Double, _ width: Double) -> some View {
        let step = [0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600].first { $0 * perSecond >= 64 } ?? 1200
        return Canvas { g, size in
            var t = 0.0
            while t * perSecond < size.width {
                let x = t * perSecond
                g.fill(Path(CGRect(x: x, y: size.height - 6, width: 1, height: 6)), with: .color(.primary.opacity(0.3)))
                let label = step < 1 ? String(format: "%d:%04.1f", Int(t) / 60, t.truncatingRemainder(dividingBy: 60)) : clock(t)
                g.draw(Text(label).font(.system(size: 10)).foregroundStyle(.secondary), at: CGPoint(x: x + 4, y: 6), anchor: .leading)
                t += step
            }
        }
        .frame(width: width, height: ruler)
        .contentShape(Rectangle())
        .gesture(scrub(perSecond))
        .accessibilityElement()
        .accessibilityLabel("Playhead")
        .accessibilityValue(clock(playhead.time))
        .accessibilityAdjustableAction { model.seek(model.time + ($0 == .increment ? 1 : -1)) }
    }

    private func scrub(_ perSecond: Double) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(space)).onChanged { model.pause(); model.seek($0.location.x / perSecond) }
    }

    // MARK: Clips

    private func clips(_ map: TimeMap, _ perSecond: Double, _ width: Double) -> some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 6).fill(.primary.opacity(0.05)).frame(width: width, height: strip)
            ForEach(Array(map.clips.enumerated()), id: \.element.id) { i, c in
                clip(c, i, map, perSecond).offset(x: map.starts[i] * perSecond + shift(i, c, map, perSecond)).zIndex(drag?.clip.id == c.id ? 1 : 0)
            }
            if let target = target(map, perSecond) {
                Capsule().fill(Color.brand).frame(width: 4, height: strip).offset(x: map.starts[target] * perSecond - 2).zIndex(2)
            }
        }
        .frame(width: width, height: strip, alignment: .topLeading)
    }

    /// Where a clip is drawn relative to its place while something is dragged.
    private func shift(_ i: Int, _ c: Clip, _ map: TimeMap, _ perSecond: Double) -> Double {
        guard let drag, let d = map.clips.firstIndex(where: { $0.id == drag.clip.id }) else { return 0 }
        switch drag.part {
        case .body: return i == d ? drag.moved : 0
        case .end: return 0
        // Keep the right edge still while the left one is dragged in. Everything closes up on release.
        case .start: return i >= d ? max(0, drag.clip.length - map.clips[d].length) * perSecond : 0
        }
    }

    /// The cut a dragged clip would land on, as a position in the current order.
    private func target(_ map: TimeMap, _ perSecond: Double) -> Int? {
        guard let drag, drag.part == .body, let d = map.clips.firstIndex(where: { $0.id == drag.clip.id }) else { return nil }
        let middle = map.starts[d] + drag.clip.length / 2 + drag.moved / perSecond
        let before = map.clips.indices.filter { $0 != d && (map.starts[$0] + map.starts[$0 + 1]) / 2 < middle }.count
        return before < d ? before : before == d ? nil : before + 1
    }

    private func clip(_ c: Clip, _ i: Int, _ map: TimeMap, _ perSecond: Double) -> some View {
        let selected = model.selection == .clip(c.id), hasEdges = selected || drag?.clip.id == c.id, width = max(4, c.length * perSecond - (i + 1 < map.clips.count ? 2 : 0))
        return picture(c, i, selected, width, perSecond)
        .contentShape(Rectangle())
        .gesture(SpatialTapGesture(coordinateSpace: .named(space)).onEnded { model.pause(); model.select(.clip(c.id)); model.seek($0.location.x / perSecond) })
        .gesture(dragging(c, .body, perSecond))
        .overlay { if width > 30 || hasEdges { edge(c, .start, selected, width, perSecond); edge(c, .end, selected, width, perSecond) } }
        .opacity(drag?.part == .body && drag?.clip.id == c.id ? 0.8 : 1)
        .accessibilityElement()
        .accessibilityLabel("Clip \(i + 1) of \(map.clips.count), \(clock(c.length.rounded()))")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { model.select(.clip(c.id)); model.seek(map.starts[i]) }
        .accessibilityAction(named: "Move earlier") { model.moveClip(c.id, to: i - 1) }
        .accessibilityAction(named: "Move later") { model.moveClip(c.id, to: i + 2) }
        .accessibilityAction(named: "Trim start") { model.trimClip(c, start: c.start + 0.5) }
        .accessibilityAction(named: "Trim end") { model.trimClip(c, end: c.end - 0.5) }
    }

    /// The filmstrip, its badges and its outline.
    private func picture(_ c: Clip, _ i: Int, _ selected: Bool, _ width: Double, _ perSecond: Double) -> some View {
        Canvas { g, size in
            // Every tile shows the frame nearest its own middle.
            let tile = strip * model.recording.size.width / model.recording.size.height, step = model.recording.duration / Double(model.thumbnailCount)
            var x = 0.0
            while x < size.width {
                let t = c.start + (x + tile / 2) / perSecond * c.speed
                if let image = model.thumbnails[min(max(0, Int(t / step)), model.thumbnailCount - 1)] {
                    g.draw(Image(decorative: image, scale: 1), in: CGRect(x: x, y: 0, width: tile, height: strip))
                }
                x += tile
            }
        }
        .frame(width: width, height: strip)
        .background(.primary.opacity(0.12))
        .overlay(alignment: .bottomLeading) {
            if width > 44, c.speed != 1 || c.isMuted {
                HStack(spacing: 4) {
                    if c.speed != 1 { Text("\(c.speed.formatted())×") }
                    if c.isMuted { Image(systemName: "speaker.slash.fill") }
                }
                .font(.caption).foregroundStyle(.white).padding(.horizontal, 5).padding(.vertical, 2)
                .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 4)).padding(.leading, selected ? 15 : 4).padding(.bottom, 4)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(selected ? Color.brand : .primary.opacity(0.25), lineWidth: selected ? 2.5 : 1))
    }

    private func edge(_ c: Clip, _ part: Part, _ selected: Bool, _ width: Double, _ perSecond: Double) -> some View {
        Rectangle().fill(selected ? Color.brand : .clear).frame(width: min(11, width / 2.5))
            .overlay { if selected { Capsule().fill(.white).frame(width: 2, height: 16) } }
            .contentShape(Rectangle())
            .pointer()
            .highPriorityGesture(dragging(c, part, perSecond))
            .clipShape(UnevenRoundedRectangle(topLeadingRadius: part == .start ? 6 : 0, bottomLeadingRadius: part == .start ? 6 : 0,
                                              bottomTrailingRadius: part == .end ? 6 : 0, topTrailingRadius: part == .end ? 6 : 0))
            .frame(width: width, height: strip, alignment: part == .start ? .leading : .trailing)
    }

    private func dragging(_ c: Clip, _ part: Part, _ perSecond: Double) -> some Gesture {
        DragGesture(minimumDistance: part == .body ? 5 : 1, coordinateSpace: .named(space))
            .updating($isHeld) { _, held, _ in held = true }
            .onChanged { g in
                if drag == nil {
                    drag = Drag(clip: c, part: part)
                    heldScale = perSecond
                    model.select(.clip(c.id))
                    model.beginDrag()
                }
                guard let drag else { return }
                let scale = heldScale ?? perSecond, seconds = g.translation.width / scale * drag.clip.speed
                switch part {
                case .body: self.drag?.moved = g.translation.width
                case .start: model.trimClip(drag.clip, start: drag.clip.start + seconds)
                case .end: model.trimClip(drag.clip, end: drag.clip.end + seconds)
                }
            }
            .onEnded { _ in
                let target = target(model.map, perSecond)
                if let target, let drag { model.moveClip(drag.clip.id, to: target) }
                finish()
            }
    }

    private func finish() {
        guard drag != nil || zoomDrag != nil else { return }
        drag = nil
        zoomDrag = nil
        heldScale = nil
        model.endDrag()
    }

    // MARK: Zooms and captions

    /// The same stretch of recording can appear in several clips, so one zoom may be drawn more than once.
    private struct Block<Item: Identifiable>: Identifiable {
        var item: Item, clip: Clip, start: Double, end: Double
        var id: String { "\(item.id) \(clip.id)" }
    }

    private func zooms(_ map: TimeMap, _ perSecond: Double, _ width: Double) -> some View {
        let blocks = model.zooms.flatMap { z in map.spans(from: z.start, to: z.end).map { Block(item: z, clip: map.clips[$0.clip], start: $0.start, end: $0.end) } }
        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 6).fill(.primary.opacity(0.05)).contentShape(Rectangle()).gesture(scrub(perSecond))
            if blocks.isEmpty {
                Text("No zooms. Use Add Zoom to place one at the playhead.").font(.callout).foregroundStyle(.secondary).padding(.horizontal, 10)
                    .frame(maxHeight: .infinity).allowsHitTesting(false)
            }
            ForEach(blocks) { zoom($0, perSecond) }
        }
        .frame(width: width, height: lane)
        .opacity(model.recording.project.strength == .off ? 0.35 : 1)
    }

    private func zoom(_ block: Block<ZoomSegment>, _ perSecond: Double) -> some View {
        let z = block.item, selected = model.selection == .zoom(z.id), width = max(10, (block.end - block.start) * perSecond), perSource = perSecond / block.clip.speed
        func edge(_ alignment: Alignment, _ apply: @escaping (ZoomSegment, Double) -> Void) -> some View {
            Capsule().fill(selected ? .white : .clear).frame(width: 3, height: 10).padding(.horizontal, 4)
                .frame(width: 10, height: lane).contentShape(Rectangle()).pointer()
                .highPriorityGesture(dragging(z, perSource, apply))
                .frame(width: width, alignment: alignment)
        }
        return RoundedRectangle(cornerRadius: 6).fill(Color.brand.opacity(selected ? 1 : 0.8))
            .frame(width: width, height: lane)
            .overlay {
                if width > 70 {
                    HStack(spacing: 4) {
                        if z.point != nil { Image(systemName: "scope") }
                        Text(String(format: "%.1f×", z.scale))
                    }.font(.caption).foregroundStyle(.white)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { model.select(.zoom(z.id)); if !(block.start...block.end ~= model.time) { model.pause(); model.seek((block.start + block.end) / 2) } }
            .gesture(dragging(z, perSource) { model.moveZoom($0, by: $1) })
            .overlay { edge(.leading) { model.resizeZoom($0, start: $1) } }
            .overlay { edge(.trailing) { model.resizeZoom($0, end: $1) } }
            .offset(x: block.start * perSecond)
            .accessibilityElement()
            .accessibilityLabel("Zoom from \(clock(block.start)) to \(clock(block.end))")
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { model.select(.zoom(z.id)) }
            .accessibilityAdjustableAction { model.moveZoom(z, by: $0 == .increment ? 0.5 : -0.5) }
    }

    private func dragging(_ zoom: ZoomSegment, _ perSecond: Double, _ apply: @escaping (ZoomSegment, Double) -> Void) -> some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .named(space))
            .updating($isHeld) { _, held, _ in held = true }
            .onChanged {
                if zoomDrag == nil { zoomDrag = zoom; model.select(.zoom(zoom.id)); model.beginDrag() }
                if let zoomDrag { apply(zoomDrag, $0.translation.width / perSecond) }
            }
            .onEnded { _ in finish() }
    }

    private func captions(_ map: TimeMap, _ perSecond: Double, _ width: Double) -> some View {
        let blocks = model.captions.flatMap { c in map.spans(from: c.start, to: c.end).map { Block(item: c, clip: map.clips[$0.clip], start: $0.start, end: $0.end) } }
        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 6).fill(.primary.opacity(0.05)).contentShape(Rectangle()).gesture(scrub(perSecond))
            ForEach(blocks) { b in
                let selected = model.selection == .caption(b.item.id), w = max(3, (b.end - b.start) * perSecond - 1)
                RoundedRectangle(cornerRadius: 6).fill(.primary.opacity(selected ? 0.4 : 0.16)).frame(width: w, height: lane)
                    .overlay(alignment: .leading) { if w > 30 { Text(b.item.text).font(.caption).lineLimit(1).padding(.horizontal, 6) } }
                    .contentShape(Rectangle())
                    .onTapGesture { model.pause(); model.select(.caption(b.item.id)); model.seek(b.start + 0.01) }
                    .offset(x: b.start * perSecond)
                    .accessibilityElement()
                    .accessibilityLabel("Caption: \(b.item.text)")
                    .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            }
        }
        .frame(width: width, height: lane)
        .opacity(model.recording.project.hidesCaptions == true ? 0.35 : 1)
    }
}

/// The playhead line. Separate, so playing moves only this.
private struct Needle: View {
    static let id = "needle"
    @ObservedObject var playhead: Playhead
    var perSecond: Double, width: Double, height: Double, follows: Bool, scroll: ScrollViewProxy

    var body: some View {
        // Positioned by a spacer, because scrolling to a view ignores offsets.
        HStack(spacing: 0) {
            Color.clear.frame(width: max(0, min(width - 2, playhead.time * perSecond)), height: 1)
            Rectangle().fill(.primary).frame(width: 2, height: height)
                .overlay(alignment: .top) { Circle().fill(.primary).frame(width: 9, height: 9) }
                .id(Self.id)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of: playhead.time) { if follows { scroll.scrollTo(Self.id, anchor: .center) } }
    }
}

private extension View {
    /// Shows the sideways resize pointer.
    func pointer() -> some View { onContinuousHover { if case .active = $0 { NSCursor.resizeLeftRight.set() } else { NSCursor.arrow.set() } } }
}
