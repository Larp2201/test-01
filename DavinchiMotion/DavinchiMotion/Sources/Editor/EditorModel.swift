import SwiftUI
import AVFoundation
import PhotosUI
import Photos
import CoreImage
import UniformTypeIdentifiers

enum PanelTab: String, CaseIterable {
    case move, colour, layer

    var title: String {
        switch self {
        case .move: return "Move"
        case .colour: return "Colour"
        case .layer: return "Layer"
        }
    }
}

enum ExportState {
    case idle
    case running(Double)
    case done(URL, Bool)
    case failed(String)

    var isActive: Bool {
        if case .idle = self { return false } else { return true }
    }

    var isRunning: Bool {
        if case .running = self { return true } else { return false }
    }
}

enum ImportError: LocalizedError {
    case unreadable, noVideoTrack

    var errorDescription: String? {
        switch self {
        case .unreadable: return "That file couldn't be read."
        case .noVideoTrack: return "That video has no picture track."
        }
    }
}

enum ExportError: LocalizedError {
    case sessionUnavailable, failed

    var errorDescription: String? {
        switch self {
        case .sessionUnavailable: return "The exporter couldn't start."
        case .failed: return "The export didn't finish."
        }
    }
}

/// A video picked from Photos, copied into the app's Media folder.
struct ImportedMovie: Transferable {
    let fileName: String

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { movie in
            SentTransferredFile(Store.media(movie.fileName))
        } importing: { received in
            let ext = received.file.pathExtension.isEmpty ? "mov" : received.file.pathExtension
            let name = UUID().uuidString + "." + ext
            try FileManager.default.copyItem(at: received.file, to: Store.media(name))
            return ImportedMovie(fileName: name)
        }
    }
}

final class EditorModel: ObservableObject {
    @Published var project: Project {
        didSet { projectChanged(from: oldValue) }
    }
    @Published var selectedID: UUID?
    @Published var currentTime: Double = 0
    @Published var isPlaying = false
    /// Timeline zoom, in points per second.
    @Published var pps: Double = 80
    @Published var tab: PanelTab = .move
    @Published var toast: String?
    @Published var exportState: ExportState = .idle
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false

    let player = AVPlayer()

    private struct CachedImage {
        let key: String
        let image: CIImage
    }

    private var undoStack: [Project] = [] { didSet { canUndo = !undoStack.isEmpty } }
    private var redoStack: [Project] = [] { didSet { canRedo = !redoStack.isEmpty } }
    private var lastUndoKey: String?
    private var source: FrameSource?
    private var trackInfo = TrackInfo()
    private var imageCache: [UUID: CachedImage] = [:]
    private var rebuildTask: Task<Void, Never>?
    private var saveTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var dragOrigin: Layer?
    private var pinchOrigin: Layer?
    private var timelineOrigin: Layer?

    init() {
        _project = Published(initialValue: EditorModel.loadProject())
        player.actionAtItemEnd = .pause
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 30),
            queue: .main
        ) { [weak self] time in
            self?.playerTimeChanged(time.seconds)
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: nil,
            queue: .main
        ) { [weak self] note in
            self?.playerReachedEnd(note.object)
        }
        scheduleRebuild(delay: 0)
    }

    private static func loadProject() -> Project {
        let url = Store.projectURL
        guard let data = try? Data(contentsOf: url) else { return Project() }
        if let project = try? JSONDecoder().decode(Project.self, from: data) {
            return project
        }
        // Keep an unreadable project instead of overwriting it.
        let backup = url.deletingLastPathComponent()
            .appendingPathComponent("project-backup-\(Int(Date().timeIntervalSince1970)).json")
        try? FileManager.default.moveItem(at: url, to: backup)
        return Project()
    }

    // MARK: - Derived values

    var duration: Double { project.duration }

    var selectedIndex: Int? {
        guard let id = selectedID else { return nil }
        return project.layers.firstIndex { $0.id == id }
    }

    var selectedLayer: Layer? {
        selectedIndex.map { project.layers[$0] }
    }

    private var keyTolerance: Double { 0.5 / Double(project.fps) }

    /// Time inside a layer, snapped to the nearest frame.
    func localTime(of layer: Layer) -> Double {
        let fps = Double(project.fps)
        return ((currentTime - layer.start) * fps).rounded() / fps
    }

    // MARK: - Reacting to edits

    private func projectChanged(from old: Project) {
        if old.structureKey != project.structureKey {
            scheduleRebuild()
        }
        source?.snapshot = makeSnapshot(for: project, trackInfo: trackInfo)
        refreshPreview()
        scheduleSave()
        if currentTime > project.duration {
            currentTime = project.duration
        }
    }

    private func makeSnapshot(for p: Project, trackInfo info: TrackInfo) -> RenderSnapshot {
        var images: [UUID: CIImage] = [:]
        var live = Set<UUID>()
        for layer in p.layers where layer.kind != .video {
            live.insert(layer.id)
            let key = layer.contentKey
            if let cached = imageCache[layer.id], cached.key == key {
                images[layer.id] = cached.image
            } else if let image = ContentRenderer.image(for: layer) {
                imageCache[layer.id] = CachedImage(key: key, image: image)
                images[layer.id] = image
            }
        }
        imageCache = imageCache.filter { live.contains($0.key) }
        return RenderSnapshot(
            canvas: p.canvasSize,
            background: p.background.ciColor,
            layers: p.layers,
            images: images,
            trackInfo: info)
    }

    /// When paused, re-assigning the video composition makes the player redraw the current frame.
    private func refreshPreview() {
        guard !isPlaying,
              let item = player.currentItem,
              let composition = item.videoComposition,
              let copy = composition.mutableCopy() as? AVVideoComposition else { return }
        item.videoComposition = copy
    }

    private func scheduleRebuild(delay: UInt64 = 120_000_000) {
        rebuildTask?.cancel()
        rebuildTask = Task { @MainActor [weak self] in
            if delay > 0 {
                try? await Task.sleep(nanoseconds: delay)
            }
            guard !Task.isCancelled else { return }
            await self?.rebuild()
        }
    }

    @MainActor
    private func rebuild() async {
        let buildProject = project
        do {
            let base = try await BaseClip.ensure()
            let built = try await CompositionBuilder.build(project: buildProject, base: base, renderScale: 0.5)
            if Task.isCancelled { return }
            trackInfo = built.trackInfo
            let newSource = FrameSource(makeSnapshot(for: project, trackInfo: built.trackInfo))
            let item = AVPlayerItem(asset: built.composition)
            item.videoComposition = built.makeVideoComposition(source: newSource)
            item.seekingWaitsForVideoCompositionRendering = true
            source = newSource
            player.replaceCurrentItem(with: item)
            seekPlayer()
            if isPlaying { player.play() }
        } catch {
            showToast("Preview error: \(error.localizedDescription)")
        }
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    func saveNow() {
        guard let data = try? JSONEncoder().encode(project) else { return }
        try? data.write(to: Store.projectURL, options: .atomic)
    }

    func showToast(_ message: String?) {
        toast = message
        toastTask?.cancel()
        guard message != nil else { return }
        toastTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }

    // MARK: - Undo

    func pushUndo(_ key: String? = nil) {
        if let key, key == lastUndoKey { return }
        lastUndoKey = key
        undoStack.append(project)
        if undoStack.count > 80 { undoStack.removeFirst() }
        redoStack.removeAll()
    }

    func undo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(project)
        lastUndoKey = nil
        project = previous
        fixSelection()
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(project)
        lastUndoKey = nil
        project = next
        fixSelection()
    }

    private func fixSelection() {
        if selectedIndex == nil { selectedID = nil }
    }

    // MARK: - Playback

    func togglePlay() {
        isPlaying ? pause() : play()
    }

    func play() {
        guard player.currentItem != nil else { return }
        if currentTime >= duration - project.frameStep {
            currentTime = 0
            seekPlayer()
        }
        isPlaying = true
        player.play()
    }

    func pause() {
        let wasPlaying = isPlaying
        player.pause()
        isPlaying = false
        if wasPlaying {
            let t = player.currentTime().seconds
            if t.isFinite { currentTime = min(max(0, t), duration) }
        }
    }

    func scrub(to time: Double) {
        if isPlaying { pause() }
        currentTime = min(max(0, time), duration)
        seekPlayer()
    }

    private func seekPlayer() {
        player.seek(
            to: CMTime(seconds: currentTime, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero)
    }

    private func playerTimeChanged(_ t: Double) {
        guard isPlaying, t.isFinite else { return }
        currentTime = min(max(0, t), duration)
    }

    private func playerReachedEnd(_ object: Any?) {
        guard let item = object as? AVPlayerItem, item === player.currentItem else { return }
        isPlaying = false
        currentTime = duration
    }

    // MARK: - Selection and layer edits

    func select(_ id: UUID?) {
        selectedID = id
        lastUndoKey = nil
    }

    func updateSelected(_ change: (inout Layer) -> Void) {
        guard let index = selectedIndex else { return }
        var layer = project.layers[index]
        change(&layer)
        project.layers[index] = layer
    }

    func binding<T>(_ key: WritableKeyPath<Layer, T>, fallback: T, undoKey: String?) -> Binding<T> {
        Binding(
            get: { [weak self] in self?.selectedLayer?[keyPath: key] ?? fallback },
            set: { [weak self] newValue in
                guard let self else { return }
                self.pushUndo(undoKey)
                self.updateSelected { $0[keyPath: key] = newValue }
            })
    }

    func setColour(_ colour: RGBA) {
        pushUndo("colour")
        updateSelected { $0.color = colour }
    }

    // MARK: - Animatable properties and keyframes

    func value(_ key: WritableKeyPath<Layer, AnimProp>) -> Double {
        guard let layer = selectedLayer else { return 0 }
        return layer[keyPath: key].at(localTime(of: layer))
    }

    func setValue(_ newValue: Double, for key: WritableKeyPath<Layer, AnimProp>) {
        guard let layer = selectedLayer else { return }
        if isPlaying { pause() }
        let t = localTime(of: layer)
        let tolerance = keyTolerance
        updateSelected { $0[keyPath: key].set(newValue, at: t, tolerance: tolerance) }
    }

    func hasKeyAtPlayhead(_ key: WritableKeyPath<Layer, AnimProp>) -> Bool {
        guard let layer = selectedLayer else { return false }
        return layer[keyPath: key].keyIndex(at: localTime(of: layer), tolerance: keyTolerance) != nil
    }

    func isAnimated(_ key: WritableKeyPath<Layer, AnimProp>) -> Bool {
        selectedLayer?[keyPath: key].isAnimated ?? false
    }

    func toggleKey(_ key: WritableKeyPath<Layer, AnimProp>) {
        guard let layer = selectedLayer else { return }
        if isPlaying { pause() }
        let t = localTime(of: layer)
        let tolerance = keyTolerance
        pushUndo()
        updateSelected { $0[keyPath: key].toggleKey(at: t, tolerance: tolerance) }
    }

    var easeAtPlayhead: Ease? {
        guard let layer = selectedLayer else { return nil }
        let t = localTime(of: layer)
        for key in Layer.animatable {
            let prop = layer[keyPath: key]
            if let i = prop.keyIndex(at: t, tolerance: keyTolerance) {
                return prop.keys[i].ease
            }
        }
        return nil
    }

    func setEaseAtPlayhead(_ ease: Ease) {
        guard let layer = selectedLayer else { return }
        let t = localTime(of: layer)
        let tolerance = keyTolerance
        pushUndo()
        updateSelected { edited in
            for key in Layer.animatable {
                if let i = edited[keyPath: key].keyIndex(at: t, tolerance: tolerance) {
                    edited[keyPath: key].keys[i].ease = ease
                }
            }
        }
    }

    func resetColour() {
        pushUndo()
        updateSelected { layer in
            layer.exposure = AnimProp(0)
            layer.contrast = AnimProp(1)
            layer.saturation = AnimProp(1)
            layer.temperature = AnimProp(0)
            layer.tint = AnimProp(0)
        }
    }

    // MARK: - Gestures on the preview

    func dragCanvas(dx: Double, dy: Double) {
        if dragOrigin == nil {
            guard let layer = selectedLayer else { return }
            if isPlaying { pause() }
            dragOrigin = layer
            pushUndo()
        }
        guard let origin = dragOrigin else { return }
        let t = localTime(of: origin)
        let tolerance = keyTolerance
        let newX = origin.x.at(t) + dx
        let newY = origin.y.at(t) + dy
        updateSelected { layer in
            layer.x.set(newX, at: t, tolerance: tolerance)
            layer.y.set(newY, at: t, tolerance: tolerance)
        }
    }

    func endCanvasDrag() { dragOrigin = nil }

    func pinchCanvas(_ magnification: Double) {
        if pinchOrigin == nil {
            guard let layer = selectedLayer else { return }
            if isPlaying { pause() }
            pinchOrigin = layer
            pushUndo()
        }
        guard let origin = pinchOrigin else { return }
        let t = localTime(of: origin)
        let tolerance = keyTolerance
        let newScale = max(0.01, origin.scale.at(t) * magnification)
        updateSelected { $0.scale.set(newScale, at: t, tolerance: tolerance) }
    }

    func endCanvasPinch() { pinchOrigin = nil }

    // MARK: - Timeline edits

    private func beginTimelineEdit() {
        guard timelineOrigin == nil, let layer = selectedLayer else { return }
        if isPlaying { pause() }
        timelineOrigin = layer
        pushUndo()
    }

    func moveSelected(by delta: Double) {
        beginTimelineEdit()
        guard let origin = timelineOrigin else { return }
        let snap = 10 / pps
        var newStart = max(0, origin.start + delta)
        if abs(newStart - currentTime) < snap {
            newStart = currentTime
        } else if abs(newStart + origin.duration - currentTime) < snap {
            newStart = max(0, currentTime - origin.duration)
        }
        let finalStart = newStart
        updateSelected { $0.start = finalStart }
    }

    func trimStart(by delta: Double) {
        beginTimelineEdit()
        guard let origin = timelineOrigin else { return }
        let minDuration = project.frameStep * 2
        let lower = origin.kind == .video ? max(0, origin.start - origin.sourceIn) : 0
        let newStart = min(max(origin.start + delta, lower), origin.end - minDuration)
        let shift = newStart - origin.start
        updateSelected { layer in
            layer.start = newStart
            layer.duration = origin.duration - shift
            if layer.kind == .video { layer.sourceIn = origin.sourceIn + shift }
            // Keep keyframes at the same place on the timeline.
            for key in Layer.animatable {
                layer[keyPath: key] = origin[keyPath: key].shifted(by: -shift)
            }
        }
    }

    func trimEnd(by delta: Double) {
        beginTimelineEdit()
        guard let origin = timelineOrigin else { return }
        let minDuration = project.frameStep * 2
        let maxDuration = origin.kind == .video ? max(minDuration, origin.sourceDuration - origin.sourceIn) : 3600
        let newDuration = min(max(origin.duration + delta, minDuration), maxDuration)
        updateSelected { $0.duration = newDuration }
    }

    func endTimelineEdit() { timelineOrigin = nil }

    func splitSelected() {
        guard let index = selectedIndex else { return }
        let layer = project.layers[index]
        let cut = currentTime - layer.start
        guard cut > project.frameStep, cut < layer.duration - project.frameStep else {
            showToast("Move the playhead inside the layer to split it")
            return
        }
        if isPlaying { pause() }
        pushUndo()
        var first = layer
        first.duration = cut
        var second = layer
        second.id = UUID()
        second.start = currentTime
        second.duration = layer.duration - cut
        if second.kind == .video { second.sourceIn += cut }
        for key in Layer.animatable {
            second[keyPath: key] = layer[keyPath: key].shifted(by: -cut)
        }
        var layers = project.layers
        layers[index] = first
        layers.insert(second, at: index)
        project.layers = layers
        selectedID = second.id
    }

    func duplicateSelected() {
        guard let index = selectedIndex else { return }
        pushUndo()
        var copy = project.layers[index]
        copy.id = UUID()
        copy.name += " copy"
        project.layers.insert(copy, at: index)
        selectedID = copy.id
    }

    func moveSelectedLayer(up: Bool) {
        guard let index = selectedIndex else { return }
        let target = up ? index - 1 : index + 1
        guard project.layers.indices.contains(target) else { return }
        pushUndo()
        project.layers.swapAt(index, target)
    }

    func toggleHidden() {
        pushUndo()
        updateSelected { $0.hidden.toggle() }
    }

    func toggleMuted() {
        pushUndo()
        updateSelected { $0.muted.toggle() }
    }

    func deleteSelected() {
        guard let index = selectedIndex else { return }
        pushUndo()
        project.layers.remove(at: index)
        selectedID = nil
    }

    // MARK: - Adding layers

    private func nextName(_ base: String, kind: LayerKind) -> String {
        "\(base) \(project.layers.filter { $0.kind == kind }.count + 1)"
    }

    private func centre(_ layer: inout Layer) {
        layer.x = AnimProp(project.width / 2)
        layer.y = AnimProp(project.height / 2)
    }

    private func fitScale(width: Double, height: Double) -> Double {
        guard width > 0, height > 0 else { return 1 }
        return min(project.width / width, project.height / height)
    }

    private func insert(_ layer: Layer, openTab: PanelTab = .move) {
        if isPlaying { pause() }
        pushUndo()
        var newLayer = layer
        newLayer.start = currentTime
        project.layers.insert(newLayer, at: 0)
        selectedID = newLayer.id
        tab = openTab
    }

    func addText() {
        var layer = Layer(name: nextName("Text", kind: .text), kind: .text)
        centre(&layer)
        insert(layer, openTab: .layer)
    }

    func addShape(_ shape: ShapeKind) {
        var layer = Layer(name: nextName(shape == .rectangle ? "Rectangle" : "Ellipse", kind: .shape), kind: .shape)
        layer.shape = shape
        layer.color = .ember
        centre(&layer)
        insert(layer)
    }

    @MainActor
    func importMedia(_ item: PhotosPickerItem) async {
        showToast("Importing…")
        do {
            if item.supportedContentTypes.contains(where: { $0.conforms(to: .movie) }) {
                guard let movie = try await item.loadTransferable(type: ImportedMovie.self) else {
                    throw ImportError.unreadable
                }
                try await addVideo(fileName: movie.fileName)
            } else {
                guard let data = try await item.loadTransferable(type: Data.self) else {
                    throw ImportError.unreadable
                }
                let ext = item.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
                let name = UUID().uuidString + "." + ext
                try data.write(to: Store.media(name), options: .atomic)
                try addImage(fileName: name)
            }
            showToast(nil)
        } catch {
            showToast("Import failed: \(error.localizedDescription)")
        }
    }

    @MainActor
    private func addVideo(fileName: String) async throws {
        let asset = AVURLAsset(url: Store.media(fileName))
        let length = try await asset.load(.duration).seconds
        guard length.isFinite, length > 0,
              let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw ImportError.noVideoTrack
        }
        let (natural, transform) = try await track.load(.naturalSize, .preferredTransform)
        let shown = CGRect(origin: .zero, size: natural).applying(transform)

        var layer = Layer(name: nextName("Video", kind: .video), kind: .video)
        layer.media = fileName
        layer.duration = length
        layer.sourceDuration = length
        centre(&layer)
        layer.scale = AnimProp(fitScale(width: Double(abs(shown.width)), height: Double(abs(shown.height))))
        insert(layer)
    }

    private func addImage(fileName: String) throws {
        guard let picture = CIImage(contentsOf: Store.media(fileName), options: [.applyOrientationProperty: true]) else {
            throw ImportError.unreadable
        }
        var layer = Layer(name: nextName("Image", kind: .image), kind: .image)
        layer.media = fileName
        centre(&layer)
        layer.scale = AnimProp(fitScale(width: Double(picture.extent.width), height: Double(picture.extent.height)))
        insert(layer)
    }

    // MARK: - Project settings

    func isAspect(_ preset: AspectPreset) -> Bool {
        preset.size.0 == project.width && preset.size.1 == project.height
    }

    func setAspect(_ preset: AspectPreset) {
        let (newWidth, newHeight) = preset.size
        guard newWidth != project.width || newHeight != project.height else { return }
        pushUndo()
        var updated = project
        let dx = (newWidth - updated.width) / 2
        let dy = (newHeight - updated.height) / 2
        updated.width = newWidth
        updated.height = newHeight
        for i in updated.layers.indices {
            updated.layers[i].x = updated.layers[i].x.offsetValues(by: dx)
            updated.layers[i].y = updated.layers[i].y.offsetValues(by: dy)
        }
        project = updated
    }

    func setFPS(_ fps: Int) {
        guard fps != project.fps else { return }
        pushUndo()
        project.fps = fps
    }

    func setBackground(_ colour: RGBA) {
        guard colour != project.background else { return }
        pushUndo()
        project.background = colour
    }

    func newProject() {
        pause()
        pushUndo()
        selectedID = nil
        currentTime = 0
        project = Project()
        seekPlayer()
    }

    // MARK: - Export

    func dismissExport() {
        if !exportState.isRunning { exportState = .idle }
    }

    @MainActor
    func export() async {
        guard !project.layers.isEmpty, !exportState.isRunning else { return }
        pause()
        exportState = .running(0)
        let exportProject = project
        do {
            let base = try await BaseClip.ensure()
            let built = try await CompositionBuilder.build(project: exportProject, base: base, renderScale: 1)
            let frozen = FrameSource(makeSnapshot(for: exportProject, trackInfo: built.trackInfo))

            guard let session = AVAssetExportSession(asset: built.composition, presetName: AVAssetExportPresetHighestQuality) else {
                throw ExportError.sessionUnavailable
            }
            let url = Store.exportsDirectory.appendingPathComponent("Davinchi-\(EditorModel.timestamp()).mp4")
            try? FileManager.default.removeItem(at: url)
            session.outputURL = url
            session.outputFileType = .mp4
            session.videoComposition = built.makeVideoComposition(source: frozen)

            let progressTask = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    self?.exportState = .running(Double(session.progress))
                    try? await Task.sleep(nanoseconds: 200_000_000)
                }
            }
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                session.exportAsynchronously { continuation.resume() }
            }
            progressTask.cancel()

            guard session.status == .completed else {
                throw session.error ?? ExportError.failed
            }

            var saved = false
            let access = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            if access == .authorized || access == .limited {
                do {
                    try await PHPhotoLibrary.shared().performChanges {
                        _ = PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
                    }
                    saved = true
                } catch {
                    saved = false
                }
            }
            exportState = .done(url, saved)
        } catch {
            exportState = .failed(error.localizedDescription)
        }
    }

    private static func timestamp() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: Date())
    }
}
