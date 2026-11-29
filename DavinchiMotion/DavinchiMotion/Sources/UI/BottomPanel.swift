import SwiftUI
import PhotosUI

/// The box at the bottom: "add" tools when nothing is selected, layer tools when something is.
struct BottomPanel: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        Group {
            if let layer = model.selectedLayer {
                LayerTools(model: model, layer: layer)
            } else {
                AddTools(model: model)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Theme.panel.ignoresSafeArea(edges: .bottom))
    }
}

// MARK: - Adding layers

struct AddTools: View {
    @ObservedObject var model: EditorModel
    @State private var pickerItem: PhotosPickerItem?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add layer")
                .font(.subheadline.bold())
                .foregroundColor(.secondary)
            HStack(spacing: 10) {
                PhotosPicker(selection: $pickerItem, matching: .any(of: [.videos, .images])) {
                    AddTile(title: "Media", icon: "photo.on.rectangle")
                }
                .buttonStyle(.plain)
                Button { model.addText() } label: {
                    AddTile(title: "Text", icon: "textformat")
                }
                .buttonStyle(.plain)
                Button { model.addShape(.rectangle) } label: {
                    AddTile(title: "Rectangle", icon: "square.fill")
                }
                .buttonStyle(.plain)
                Button { model.addShape(.ellipse) } label: {
                    AddTile(title: "Ellipse", icon: "circle.fill")
                }
                .buttonStyle(.plain)
            }
            Text("Tap a layer in the timeline to edit it. With a layer selected, drag on the preview to move it and pinch to scale it.")
                .font(.caption)
                .foregroundColor(.secondary)
            Spacer(minLength: 0)
        }
        .padding(16)
        .onChange(of: pickerItem) { item in
            guard let item else { return }
            pickerItem = nil
            Task { await model.importMedia(item) }
        }
    }
}

struct AddTile: View {
    let title: String
    let icon: String

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 20, weight: .semibold))
            Text(title)
                .font(.system(size: 11, weight: .medium))
        }
        .foregroundColor(.white)
        .frame(maxWidth: .infinity)
        .frame(height: 72)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.raised))
    }
}

// MARK: - Layer tools

struct LayerTools: View {
    @ObservedObject var model: EditorModel
    let layer: Layer

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: layer.kind.icon)
                    .foregroundColor(layer.kind.tint)
                Text(layer.name)
                    .font(.subheadline.bold())
                    .lineLimit(1)
                Spacer()
                Button { model.select(nil) } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ToolChip("Split", "scissors") { model.splitSelected() }
                    ToolChip("Duplicate", "plus.square.on.square") { model.duplicateSelected() }
                    ToolChip("Up", "arrow.up") { model.moveSelectedLayer(up: true) }
                    ToolChip("Down", "arrow.down") { model.moveSelectedLayer(up: false) }
                    ToolChip(layer.hidden ? "Show" : "Hide", layer.hidden ? "eye" : "eye.slash") { model.toggleHidden() }
                    if layer.kind == .video {
                        ToolChip(layer.muted ? "Unmute" : "Mute", layer.muted ? "speaker.wave.2" : "speaker.slash") { model.toggleMuted() }
                    }
                    ToolChip("Delete", "trash", destructive: true) { model.deleteSelected() }
                }
            }

            Picker("Panel", selection: $model.tab) {
                ForEach(PanelTab.allCases, id: \.self) { tab in
                    Text(tab.title).tag(tab)
                }
            }
            .pickerStyle(.segmented)

            ScrollView {
                Group {
                    switch model.tab {
                    case .move:
                        MoveTab(model: model)
                    case .colour:
                        ColourTab(model: model)
                    case .layer:
                        LayerTab(model: model, layer: layer)
                    }
                }
                .padding(.bottom, 14)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
    }
}

struct ToolChip: View {
    let title: String
    let icon: String
    let destructive: Bool
    let action: () -> Void

    init(_ title: String, _ icon: String, destructive: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.icon = icon
        self.destructive = destructive
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .semibold))
                Text(title)
                    .font(.system(size: 10, weight: .medium))
            }
            .frame(width: 62, height: 46)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.raised))
            .foregroundColor(destructive ? .red : .white)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Property rows

/// A slider for an animatable property, with a keyframe diamond on the right.
struct PropRow: View {
    @ObservedObject var model: EditorModel
    let label: String
    let key: WritableKeyPath<Layer, AnimProp>
    let range: ClosedRange<Double>
    let format: String

    var body: some View {
        let current = model.value(key)
        HStack(spacing: 8) {
            Text(label)
                .font(.caption)
                .foregroundColor(.secondary)
                .frame(width: 62, alignment: .leading)
            Slider(
                value: Binding(
                    get: { min(max(model.value(key), range.lowerBound), range.upperBound) },
                    set: { model.setValue($0, for: key) }),
                in: range,
                onEditingChanged: { editing in
                    if editing { model.pushUndo() }
                })
                .tint(Theme.accent)
            Text(String(format: format, current))
                .font(.caption.monospacedDigit())
                .frame(width: 50, alignment: .trailing)
            Button { model.toggleKey(key) } label: {
                Image(systemName: model.hasKeyAtPlayhead(key) ? "diamond.fill" : "diamond")
                    .foregroundColor(model.isAnimated(key) ? Theme.accent : .secondary)
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
        }
    }
}

struct MoveTab: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        let w = model.project.width
        let h = model.project.height
        VStack(spacing: 8) {
            PropRow(model: model, label: "X", key: \.x, range: -w...(w * 2), format: "%.0f")
            PropRow(model: model, label: "Y", key: \.y, range: -h...(h * 2), format: "%.0f")
            PropRow(model: model, label: "Scale", key: \.scale, range: 0.05...4, format: "%.2f")
            PropRow(model: model, label: "Rotation", key: \.rotation, range: -360...360, format: "%.0f°")
            PropRow(model: model, label: "Opacity", key: \.opacity, range: 0...1, format: "%.2f")
            if let ease = model.easeAtPlayhead {
                HStack {
                    Text("Easing")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .frame(width: 62, alignment: .leading)
                    Picker("Easing", selection: Binding(get: { ease }, set: { model.setEaseAtPlayhead($0) })) {
                        ForEach(Ease.allCases, id: \.self) { option in
                            Text(option.title).tag(option)
                        }
                    }
                    .pickerStyle(.segmented)
                }
            }
            Text("Tap ◆ to set a keyframe at the playhead. Once a property has keyframes, changing it adds more.")
                .font(.caption2)
                .foregroundColor(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct ColourTab: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        VStack(spacing: 8) {
            PropRow(model: model, label: "Exposure", key: \.exposure, range: -3...3, format: "%.2f")
            PropRow(model: model, label: "Contrast", key: \.contrast, range: 0.5...2, format: "%.2f")
            PropRow(model: model, label: "Saturation", key: \.saturation, range: 0...2, format: "%.2f")
            PropRow(model: model, label: "Temp", key: \.temperature, range: -100...100, format: "%.0f")
            PropRow(model: model, label: "Tint", key: \.tint, range: -100...100, format: "%.0f")
            Button("Reset colour") { model.resetColour() }
                .font(.caption.bold())
                .foregroundColor(Theme.accent)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct LayerTab: View {
    @ObservedObject var model: EditorModel
    let layer: Layer
    @FocusState private var typing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            labeled("Name") {
                TextField("Name", text: model.binding(\.name, fallback: layer.name, undoKey: "name"))
                    .textFieldStyle(.roundedBorder)
                    .focused($typing)
            }

            switch layer.kind {
            case .text:
                labeled("Text") {
                    TextField("Text", text: model.binding(\.text, fallback: layer.text, undoKey: "text"), axis: .vertical)
                        .lineLimit(1...4)
                        .textFieldStyle(.roundedBorder)
                        .focused($typing)
                }
                labeled("Size") {
                    Slider(value: model.binding(\.fontSize, fallback: layer.fontSize, undoKey: "fontSize"), in: 20...600)
                        .tint(Theme.accent)
                }
                Toggle("Bold", isOn: model.binding(\.bold, fallback: layer.bold, undoKey: nil))
                    .tint(Theme.accent)
                ColorPicker("Colour", selection: colourBinding, supportsOpacity: false)
            case .shape:
                Picker("Shape", selection: model.binding(\.shape, fallback: layer.shape, undoKey: nil)) {
                    ForEach(ShapeKind.allCases, id: \.self) { shape in
                        Text(shape.rawValue.capitalized).tag(shape)
                    }
                }
                .pickerStyle(.segmented)
                labeled("Width") {
                    Slider(value: model.binding(\.shapeWidth, fallback: layer.shapeWidth, undoKey: "shapeWidth"), in: 10...3000)
                        .tint(Theme.accent)
                }
                labeled("Height") {
                    Slider(value: model.binding(\.shapeHeight, fallback: layer.shapeHeight, undoKey: "shapeHeight"), in: 10...3000)
                        .tint(Theme.accent)
                }
                ColorPicker("Colour", selection: colourBinding, supportsOpacity: false)
            case .video:
                Text("Using \(String(format: "%.1f", layer.duration))s of a \(String(format: "%.1f", layer.sourceDuration))s clip.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Text("Drag the white handles on the timeline to trim.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            case .image:
                Text("Drag the white handles on the timeline to change how long it shows.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            if typing {
                Button("Done typing") { typing = false }
                    .font(.subheadline.bold())
                    .foregroundColor(Theme.accent)
            }
        }
        .font(.subheadline)
    }

    private var colourBinding: Binding<Color> {
        Binding(
            get: { (model.selectedLayer?.color ?? layer.color).swiftUIColor },
            set: { model.setColour(RGBA(uiColor: UIColor($0))) })
    }

    private func labeled<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        HStack {
            Text(title)
                .font(.caption)
                .foregroundColor(.secondary)
                .frame(width: 52, alignment: .leading)
            content()
        }
    }
}
