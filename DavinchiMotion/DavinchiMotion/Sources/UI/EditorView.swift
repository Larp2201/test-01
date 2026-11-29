import SwiftUI
import AVFoundation

struct EditorView: View {
    @StateObject private var model = EditorModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        VStack(spacing: 0) {
            TopBar(model: model)
            PreviewArea(model: model)
                .frame(maxHeight: .infinity)
            TransportBar(model: model)
            TimelinePanel(model: model)
                .frame(height: 150)
            BottomPanel(model: model)
                .frame(height: 250)
        }
        .background(Theme.background.ignoresSafeArea())
        .overlay(alignment: .top) {
            if let message = model.toast {
                Text(message)
                    .font(.footnote.weight(.medium))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Capsule().fill(Theme.raised))
                    .padding(.top, 54)
            }
        }
        .sheet(isPresented: Binding(
            get: { model.exportState.isActive },
            set: { shown in if !shown { model.dismissExport() } }
        )) {
            ExportSheet(model: model)
        }
        .onChange(of: scenePhase) { phase in
            if phase != .active {
                model.pause()
                model.saveNow()
            }
        }
    }
}

// MARK: - Top bar

struct TopBar: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        HStack(spacing: 14) {
            Text("Davinchi Motion")
                .font(.headline)
            Spacer()
            Menu {
                Section("Canvas") {
                    ForEach(AspectPreset.allCases) { preset in
                        Button {
                            model.setAspect(preset)
                        } label: {
                            Label(preset.label, systemImage: model.isAspect(preset) ? "checkmark" : "rectangle")
                        }
                    }
                }
                Section("Frame rate") {
                    ForEach([24, 30, 60], id: \.self) { fps in
                        Button {
                            model.setFPS(fps)
                        } label: {
                            Label("\(fps) fps", systemImage: model.project.fps == fps ? "checkmark" : "speedometer")
                        }
                    }
                }
                Section("Background") {
                    Button("Black") { model.setBackground(.black) }
                    Button("White") { model.setBackground(.white) }
                }
                Section {
                    Button(role: .destructive) {
                        model.newProject()
                    } label: {
                        Label("New project", systemImage: "doc.badge.plus")
                    }
                }
            } label: {
                Image(systemName: "gearshape")
                    .font(.title3)
                    .foregroundColor(.white)
            }
            Button {
                Task { await model.export() }
            } label: {
                Text("Export")
                    .font(.subheadline.bold())
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(Capsule().fill(Theme.accent))
                    .foregroundColor(.black)
            }
            .buttonStyle(.plain)
            .disabled(model.project.layers.isEmpty || model.exportState.isRunning)
            .opacity(model.project.layers.isEmpty ? 0.4 : 1)
        }
        .padding(.horizontal, 16)
        .frame(height: 48)
    }
}

// MARK: - Preview

struct PreviewArea: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        GeometryReader { geo in
            let canvasWidth = model.project.width
            let canvasHeight = model.project.height
            let fit = max(0.0001, min(Double(geo.size.width) / canvasWidth, Double(geo.size.height) / canvasHeight))
            ZStack {
                PlayerView(player: model.player)
                    .frame(width: canvasWidth * fit, height: canvasHeight * fit)
                    .overlay(Rectangle().stroke(Color.white.opacity(0.12), lineWidth: 1))
                if model.project.layers.isEmpty {
                    Text("Add a video, image, text or shape below")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { gesture in
                        model.dragCanvas(
                            dx: Double(gesture.translation.width) / fit,
                            dy: Double(gesture.translation.height) / fit)
                    }
                    .onEnded { _ in model.endCanvasDrag() }
            )
            .simultaneousGesture(
                MagnificationGesture()
                    .onChanged { amount in model.pinchCanvas(Double(amount)) }
                    .onEnded { _ in model.endCanvasPinch() }
            )
        }
        .padding(10)
    }
}

struct PlayerView: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> PlayerContainerView {
        let view = PlayerContainerView()
        view.playerLayer.player = player
        view.playerLayer.videoGravity = .resizeAspect
        view.backgroundColor = .black
        return view
    }

    func updateUIView(_ uiView: PlayerContainerView, context: Context) {
        if uiView.playerLayer.player !== player {
            uiView.playerLayer.player = player
        }
    }
}

final class PlayerContainerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}

// MARK: - Transport

struct TransportBar: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        HStack(spacing: 18) {
            Button { model.undo() } label: {
                Image(systemName: "arrow.uturn.backward")
            }
            .disabled(!model.canUndo)
            Button { model.redo() } label: {
                Image(systemName: "arrow.uturn.forward")
            }
            .disabled(!model.canRedo)
            Spacer()
            Button { model.togglePlay() } label: {
                Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                    .font(.title2)
                    .frame(width: 44, height: 36)
            }
            Spacer()
            Text("\(Timecode.string(model.currentTime, fps: model.project.fps)) / \(Timecode.string(model.duration, fps: model.project.fps))")
                .font(.caption.monospacedDigit())
                .foregroundColor(.secondary)
        }
        .buttonStyle(.plain)
        .foregroundColor(.white)
        .padding(.horizontal, 16)
        .frame(height: 44)
    }
}

// MARK: - Export sheet

struct ExportSheet: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        VStack(spacing: 18) {
            switch model.exportState {
            case .idle:
                EmptyView()
            case .running(let progress):
                ProgressView(value: min(max(progress, 0), 1))
                    .tint(Theme.accent)
                Text("Exporting… \(Int(progress * 100))%")
                    .font(.headline)
                Text("Keep the app open until it finishes.")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            case .done(let url, let saved):
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 52))
                    .foregroundColor(.green)
                Text(saved ? "Saved to Photos" : "Export finished")
                    .font(.headline)
                ShareLink(item: url) {
                    Label("Share video", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.bordered)
                Button("Done") { model.dismissExport() }
            case .failed(let message):
                Image(systemName: "xmark.octagon.fill")
                    .font(.system(size: 52))
                    .foregroundColor(.red)
                Text("Export failed")
                    .font(.headline)
                Text(message)
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                Button("Close") { model.dismissExport() }
            }
        }
        .padding(28)
        .presentationDetents([.medium])
        .interactiveDismissDisabled(model.exportState.isRunning)
    }
}
