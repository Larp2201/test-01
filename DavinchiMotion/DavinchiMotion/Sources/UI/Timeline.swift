import SwiftUI

/// Alight-style timeline: the playhead stays in the centre and the layers slide under it.
/// Drag sideways to scrub, up and down to scroll layers, pinch to zoom.
struct TimelinePanel: View {
    @ObservedObject var model: EditorModel
    @State private var verticalOffset: Double = 0
    @State private var dragAxis: Axis?
    @State private var scrubStart: Double = 0
    @State private var verticalStart: Double = 0
    @State private var zoomStart: Double?

    static let rowHeight: Double = 34
    static let rowGap: Double = 6
    static let rulerHeight: Double = 22

    var body: some View {
        GeometryReader { geo in
            let width = Double(geo.size.width)
            let height = Double(geo.size.height)
            let pps = model.pps
            let originX = width / 2 - model.currentTime * pps
            let rowStride = Self.rowHeight + Self.rowGap
            let rowsHeight = max(0, height - Self.rulerHeight)
            let contentHeight = Double(model.project.layers.count) * rowStride + Self.rowGap
            let maxOffset = max(0, contentHeight - rowsHeight)
            let offset = min(verticalOffset, maxOffset)

            ZStack(alignment: .topLeading) {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { model.select(nil) }

                RulerView(originX: originX, pps: pps, duration: model.duration)
                    .frame(width: width, height: Self.rulerHeight)
                    .allowsHitTesting(false)

                ZStack(alignment: .topLeading) {
                    ForEach(Array(model.project.layers.enumerated()), id: \.element.id) { index, layer in
                        LayerBar(model: model, layer: layer, pps: pps, selected: layer.id == model.selectedID)
                            .offset(
                                x: originX + layer.start * pps,
                                y: Self.rowGap + Double(index) * rowStride - offset)
                    }
                }
                .frame(width: width, height: rowsHeight, alignment: .topLeading)
                .clipped()
                .offset(y: Self.rulerHeight)

                if model.project.layers.isEmpty {
                    Text("Your layers will show up here")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .frame(width: width, height: height)
                        .allowsHitTesting(false)
                }

                Rectangle()
                    .fill(Theme.accent)
                    .frame(width: 2, height: height)
                    .offset(x: width / 2 - 1)
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .gesture(scrubGesture(maxOffset: maxOffset))
            .simultaneousGesture(zoomGesture)
        }
        .background(Theme.panel)
        .clipped()
    }

    private func scrubGesture(maxOffset: Double) -> some Gesture {
        DragGesture(minimumDistance: 3)
            .onChanged { gesture in
                if dragAxis == nil {
                    dragAxis = abs(gesture.translation.width) >= abs(gesture.translation.height) ? .horizontal : .vertical
                    scrubStart = model.currentTime
                    verticalStart = min(verticalOffset, maxOffset)
                }
                if dragAxis == .horizontal {
                    model.scrub(to: scrubStart - Double(gesture.translation.width) / model.pps)
                } else {
                    verticalOffset = min(max(0, verticalStart - Double(gesture.translation.height)), maxOffset)
                }
            }
            .onEnded { _ in dragAxis = nil }
    }

    private var zoomGesture: some Gesture {
        MagnificationGesture()
            .onChanged { amount in
                if zoomStart == nil { zoomStart = model.pps }
                model.pps = min(max((zoomStart ?? 80) * Double(amount), 8), 800)
            }
            .onEnded { _ in zoomStart = nil }
    }
}

// MARK: - Ruler

struct RulerView: View {
    let originX: Double
    let pps: Double
    let duration: Double

    var body: some View {
        Canvas { context, size in
            let width = Double(size.width)
            let height = Double(size.height)
            let major = RulerView.majorStep(pps)
            let minor = major / 5
            var index = max(0, Int(floor(-originX / pps / minor)))
            while true {
                let t = Double(index) * minor
                let x = originX + t * pps
                if x > width || t > duration + major { break }
                let isMajor = index % 5 == 0
                let tick: Double = isMajor ? 9 : 4
                context.fill(
                    Path(CGRect(x: x, y: height - tick, width: 1, height: tick)),
                    with: .color(.white.opacity(isMajor ? 0.55 : 0.25)))
                if isMajor {
                    let label = RulerView.label(Double(index / 5) * major)
                    context.draw(
                        Text(label).font(.system(size: 9, weight: .medium)).foregroundColor(.white.opacity(0.55)),
                        at: CGPoint(x: x + 3, y: 2),
                        anchor: .topLeading)
                }
                index += 1
            }
            let endX = originX + duration * pps
            context.fill(
                Path(CGRect(x: endX, y: 0, width: 1, height: height)),
                with: .color(Theme.accent.opacity(0.5)))
        }
    }

    static func majorStep(_ pps: Double) -> Double {
        for step in [0.1, 0.2, 0.5, 1, 2, 5, 10, 15, 30, 60] where step * pps >= 48 {
            return step
        }
        return 120
    }

    static func label(_ t: Double) -> String {
        if t >= 60 { return String(format: "%d:%02d", Int(t) / 60, Int(t) % 60) }
        if abs(t - t.rounded()) < 0.001 { return "\(Int(t.rounded()))s" }
        return String(format: "%.1f", t)
    }
}

// MARK: - Layer bar

struct LayerBar: View {
    @ObservedObject var model: EditorModel
    let layer: Layer
    let pps: Double
    let selected: Bool

    var body: some View {
        let width = max(layer.duration * pps, 6)
        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(layer.kind.tint.opacity(layer.hidden ? 0.35 : 0.9))

            HStack(spacing: 5) {
                Image(systemName: layer.kind.icon)
                Text(layer.name).lineLimit(1)
                if layer.hidden { Image(systemName: "eye.slash") }
                if layer.kind == .video && layer.muted { Image(systemName: "speaker.slash") }
            }
            .font(.system(size: 11, weight: .semibold))
            .foregroundColor(.white)
            .padding(.leading, selected ? 20 : 8)
            .frame(width: width, alignment: .leading)
            .clipped()

            ForEach(layer.keyframeTimes, id: \.self) { t in
                Rectangle()
                    .fill(Color.white)
                    .frame(width: 7, height: 7)
                    .rotationEffect(.degrees(45))
                    .offset(x: t * pps - 3.5, y: TimelinePanel.rowHeight / 2 - 6)
            }

            if selected {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(Color.white, lineWidth: 2)
                HStack(spacing: 0) {
                    handle(left: true)
                    Spacer(minLength: 0)
                    handle(left: false)
                }
            }
        }
        .frame(width: width, height: TimelinePanel.rowHeight)
        .contentShape(Rectangle())
        .onTapGesture { model.select(layer.id) }
        .gesture(moveGesture, including: selected ? .all : .subviews)
    }

    private var moveGesture: some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .global)
            .onChanged { gesture in
                model.moveSelected(by: Double(gesture.translation.width) / pps)
            }
            .onEnded { _ in model.endTimelineEdit() }
    }

    private func handle(left: Bool) -> some View {
        RoundedRectangle(cornerRadius: 4, style: .continuous)
            .fill(Color.white)
            .frame(width: 14)
            .overlay(
                Image(systemName: left ? "chevron.compact.left" : "chevron.compact.right")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(.black)
            )
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { gesture in
                        let delta = Double(gesture.translation.width) / pps
                        if left {
                            model.trimStart(by: delta)
                        } else {
                            model.trimEnd(by: delta)
                        }
                    }
                    .onEnded { _ in model.endTimelineEdit() }
            )
    }
}
