import Foundation
import CoreGraphics

// MARK: - Keyframes

enum Ease: String, Codable, CaseIterable {
    case linear, smooth, hold

    var title: String {
        switch self {
        case .linear: return "Linear"
        case .smooth: return "Smooth"
        case .hold: return "Hold"
        }
    }
}

struct Keyframe: Codable, Equatable {
    /// Seconds from the start of the layer, so animation moves with the clip.
    var time: Double
    var value: Double
    /// Easing used from this keyframe to the next one.
    var ease: Ease = .smooth
}

/// A number that can either be a fixed value or animated with keyframes.
struct AnimProp: Codable, Equatable {
    var value: Double
    var keys: [Keyframe] = []

    init(_ value: Double) {
        self.value = value
    }

    var isAnimated: Bool { !keys.isEmpty }

    /// The value at a time in seconds from the start of the layer.
    func at(_ t: Double) -> Double {
        guard let first = keys.first, let last = keys.last else { return value }
        if t <= first.time { return first.value }
        if t >= last.time { return last.value }
        for i in 0..<(keys.count - 1) {
            let a = keys[i]
            let b = keys[i + 1]
            guard t >= a.time, t <= b.time else { continue }
            let span = b.time - a.time
            var p = span > 0 ? (t - a.time) / span : 1
            switch a.ease {
            case .linear: break
            case .smooth: p = p * p * (3 - 2 * p)
            case .hold: p = 0
            }
            return a.value + (b.value - a.value) * p
        }
        return last.value
    }

    func keyIndex(at t: Double, tolerance: Double) -> Int? {
        keys.firstIndex { abs($0.time - t) <= tolerance }
    }

    /// Sets the value. Once a property has keyframes, editing it adds or updates a keyframe.
    mutating func set(_ newValue: Double, at t: Double, tolerance: Double) {
        if keys.isEmpty {
            value = newValue
            return
        }
        if let i = keyIndex(at: t, tolerance: tolerance) {
            keys[i].value = newValue
        } else {
            keys.append(Keyframe(time: t, value: newValue))
            keys.sort { $0.time < $1.time }
        }
    }

    mutating func toggleKey(at t: Double, tolerance: Double) {
        let current = at(t)
        if let i = keyIndex(at: t, tolerance: tolerance) {
            keys.remove(at: i)
            if keys.isEmpty { value = current }
        } else {
            keys.append(Keyframe(time: t, value: current))
            keys.sort { $0.time < $1.time }
        }
    }

    func shifted(by delta: Double) -> AnimProp {
        var copy = self
        for i in copy.keys.indices { copy.keys[i].time += delta }
        return copy
    }

    func offsetValues(by delta: Double) -> AnimProp {
        var copy = self
        copy.value += delta
        for i in copy.keys.indices { copy.keys[i].value += delta }
        return copy
    }
}

// MARK: - Colour

struct RGBA: Codable, Equatable, Hashable {
    var r: Double
    var g: Double
    var b: Double
    var a: Double = 1

    static let white = RGBA(r: 1, g: 1, b: 1)
    static let black = RGBA(r: 0, g: 0, b: 0)
    static let ember = RGBA(r: 1, g: 0.42, b: 0.21)
}

// MARK: - Layers

enum LayerKind: String, Codable {
    case video, image, text, shape
}

enum ShapeKind: String, Codable, CaseIterable {
    case rectangle, ellipse
}

struct Layer: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    var kind: LayerKind

    /// File name inside the app's Media folder (video and image layers).
    var media: String? = nil

    // Timing, in seconds.
    var start: Double = 0
    var duration: Double = 5
    var sourceIn: Double = 0
    var sourceDuration: Double = 0

    var hidden = false
    var muted = false

    // Text and shape content.
    var text = "Text"
    var fontSize: Double = 140
    var bold = true
    var color = RGBA.white
    var shape = ShapeKind.rectangle
    var shapeWidth: Double = 500
    var shapeHeight: Double = 500

    // Transform. Position is the layer's centre in canvas pixels, from the top left.
    var x = AnimProp(540)
    var y = AnimProp(960)
    var scale = AnimProp(1)
    var rotation = AnimProp(0)
    var opacity = AnimProp(1)

    // Colour.
    var exposure = AnimProp(0)
    var contrast = AnimProp(1)
    var saturation = AnimProp(1)
    var temperature = AnimProp(0)
    var tint = AnimProp(0)

    static let animatable: [WritableKeyPath<Layer, AnimProp>] = [
        \.x, \.y, \.scale, \.rotation, \.opacity,
        \.exposure, \.contrast, \.saturation, \.temperature, \.tint
    ]

    var end: Double { start + duration }

    var keyframeTimes: [Double] {
        var times = Set<Double>()
        for key in Layer.animatable {
            for k in self[keyPath: key].keys { times.insert(k.time) }
        }
        return times.sorted()
    }

    /// Changes whenever the layer's rendered picture (not its transform) changes.
    var contentKey: String {
        switch kind {
        case .image: return "img|\(media ?? "")"
        case .text: return "txt|\(text)|\(fontSize)|\(bold)|\(color)"
        case .shape: return "shp|\(shape.rawValue)|\(shapeWidth)|\(shapeHeight)|\(color)"
        case .video: return "vid"
        }
    }
}

// MARK: - Project

struct Project: Codable, Equatable {
    var version = 1
    var width: Double = 1080
    var height: Double = 1920
    var fps = 30
    var background = RGBA.black
    var layers: [Layer] = []

    var canvasSize: CGSize { CGSize(width: width, height: height) }
    var duration: Double { max(3, layers.map(\.end).max() ?? 0) }
    var frameStep: Double { 1 / Double(fps) }
}

enum AspectPreset: String, CaseIterable, Identifiable {
    case portrait, landscape, square, feed

    var id: String { rawValue }

    var label: String {
        switch self {
        case .portrait: return "9:16 Portrait"
        case .landscape: return "16:9 Landscape"
        case .square: return "1:1 Square"
        case .feed: return "4:5 Feed"
        }
    }

    var size: (Double, Double) {
        switch self {
        case .portrait: return (1080, 1920)
        case .landscape: return (1920, 1080)
        case .square: return (1080, 1080)
        case .feed: return (1080, 1350)
        }
    }
}

// MARK: - What forces the video timeline to be rebuilt

struct VideoKey: Equatable {
    var id: UUID
    var media: String?
    var start: Double
    var duration: Double
    var sourceIn: Double
    var muted: Bool
}

struct StructureKey: Equatable {
    var width: Double
    var height: Double
    var fps: Int
    var duration: Double
    var videos: [VideoKey]
}

extension Project {
    var structureKey: StructureKey {
        StructureKey(
            width: width,
            height: height,
            fps: fps,
            duration: duration,
            videos: layers
                .filter { $0.kind == .video }
                .map { VideoKey(id: $0.id, media: $0.media, start: $0.start, duration: $0.duration, sourceIn: $0.sourceIn, muted: $0.muted) }
                .sorted { $0.id.uuidString < $1.id.uuidString }
        )
    }
}
