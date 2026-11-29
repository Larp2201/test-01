import UIKit
import CoreImage
import ImageIO
import AVFoundation

// MARK: - Colour helpers

extension RGBA {
    var uiColor: UIColor { UIColor(red: r, green: g, blue: b, alpha: a) }
    var ciColor: CIColor { CIColor(red: r, green: g, blue: b, alpha: a) }

    init(uiColor: UIColor) {
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 1
        uiColor.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        self.init(
            r: Double(min(max(red, 0), 1)),
            g: Double(min(max(green, 0), 1)),
            b: Double(min(max(blue, 0), 1)),
            a: Double(min(max(alpha, 0), 1)))
    }
}

// MARK: - Shared render state

/// Which composition track holds each video layer, and how it's rotated.
struct TrackInfo {
    var ids: [UUID: CMPersistentTrackID] = [:]
    var orientations: [UUID: CGImagePropertyOrientation] = [:]
}

/// Everything the compositor needs to draw a frame.
struct RenderSnapshot {
    var canvas: CGSize
    var background: CIColor
    /// Top layer first, the same order as the timeline.
    var layers: [Layer]
    /// Pre-rendered pictures for image, text and shape layers.
    var images: [UUID: CIImage]
    var trackInfo: TrackInfo
}

/// Thread-safe box the editor updates while the video engine reads from it.
final class FrameSource: @unchecked Sendable {
    private let lock = NSLock()
    private var current: RenderSnapshot

    init(_ snapshot: RenderSnapshot) {
        current = snapshot
    }

    var snapshot: RenderSnapshot {
        get {
            lock.lock()
            defer { lock.unlock() }
            return current
        }
        set {
            lock.lock()
            current = newValue
            lock.unlock()
        }
    }
}

// MARK: - Layer pictures

enum ContentRenderer {
    static func image(for layer: Layer) -> CIImage? {
        switch layer.kind {
        case .image:
            guard let name = layer.media else { return nil }
            return CIImage(contentsOf: Store.media(name), options: [.applyOrientationProperty: true])
        case .text:
            return text(layer)
        case .shape:
            return shape(layer)
        case .video:
            return nil
        }
    }

    private static func rendererFormat() -> UIGraphicsImageRendererFormat {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        return format
    }

    private static func text(_ layer: Layer) -> CIImage? {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        let font = UIFont.systemFont(ofSize: CGFloat(max(layer.fontSize, 4)), weight: layer.bold ? .heavy : .regular)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: layer.color.uiColor,
            .paragraphStyle: paragraph
        ]
        let string = NSAttributedString(string: layer.text.isEmpty ? " " : layer.text, attributes: attributes)
        let bounds = string.boundingRect(
            with: CGSize(width: 6000, height: 6000),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil)
        let pad: CGFloat = 8
        let textWidth = ceil(bounds.width)
        let textHeight = ceil(bounds.height)
        let size = CGSize(width: max(textWidth, 1) + pad * 2, height: max(textHeight, 1) + pad * 2)
        let picture = UIGraphicsImageRenderer(size: size, format: rendererFormat()).image { _ in
            string.draw(
                with: CGRect(x: pad, y: pad, width: textWidth, height: textHeight),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                context: nil)
        }
        return picture.cgImage.map { CIImage(cgImage: $0) }
    }

    private static func shape(_ layer: Layer) -> CIImage? {
        let size = CGSize(width: max(layer.shapeWidth, 1), height: max(layer.shapeHeight, 1))
        let fill = layer.color.uiColor
        let kind = layer.shape
        let picture = UIGraphicsImageRenderer(size: size, format: rendererFormat()).image { _ in
            fill.setFill()
            let rect = CGRect(origin: .zero, size: size)
            switch kind {
            case .rectangle: UIBezierPath(rect: rect).fill()
            case .ellipse: UIBezierPath(ovalIn: rect).fill()
            }
        }
        return picture.cgImage.map { CIImage(cgImage: $0) }
    }
}

// MARK: - Frame compositing

enum Renderer {
    /// Draws one frame at canvas resolution. Core Image uses a bottom-left origin,
    /// so layer Y positions (top-left origin) are flipped here.
    static func compose(_ s: RenderSnapshot, time: Double, videoFrame: (UUID) -> CIImage?) -> CIImage {
        let canvasRect = CGRect(origin: .zero, size: s.canvas)
        let canvasHeight = Double(s.canvas.height)
        var output = CIImage(color: s.background).cropped(to: canvasRect)

        for layer in s.layers.reversed() where !layer.hidden {
            guard time >= layer.start, time < layer.end else { continue }
            let local = time - layer.start

            let source: CIImage?
            if layer.kind == .video {
                let orientation = s.trackInfo.orientations[layer.id] ?? .up
                source = videoFrame(layer.id).map { $0.oriented(orientation) }
            } else {
                source = s.images[layer.id]
            }
            guard var image = source, !image.extent.isEmpty, !image.extent.isInfinite else { continue }

            image = image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
            let width = Double(image.extent.width)
            let height = Double(image.extent.height)

            image = applyColour(image, layer: layer, time: local)

            let opacity = min(max(layer.opacity.at(local), 0), 1)
            if opacity <= 0.001 { continue }
            if opacity < 0.999 {
                image = image.applyingFilter("CIColorMatrix", parameters: [
                    "inputAVector": CIVector(x: 0, y: 0, z: 0, w: CGFloat(opacity))
                ])
            }

            let scale = layer.scale.at(local)
            let angle = layer.rotation.at(local) * Double.pi / 180
            let centreX = layer.x.at(local)
            let centreY = canvasHeight - layer.y.at(local)

            let transform = CGAffineTransform(translationX: CGFloat(-width / 2), y: CGFloat(-height / 2))
                .concatenating(CGAffineTransform(scaleX: CGFloat(scale), y: CGFloat(scale)))
                .concatenating(CGAffineTransform(rotationAngle: CGFloat(-angle)))
                .concatenating(CGAffineTransform(translationX: CGFloat(centreX), y: CGFloat(centreY)))

            output = image.transformed(by: transform).composited(over: output)
        }
        return output.cropped(to: canvasRect)
    }

    static func applyColour(_ image: CIImage, layer: Layer, time t: Double) -> CIImage {
        var out = image

        let exposure = layer.exposure.at(t)
        if abs(exposure) > 0.001 {
            out = out.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: exposure])
        }

        let contrast = layer.contrast.at(t)
        let saturation = layer.saturation.at(t)
        if abs(contrast - 1) > 0.001 || abs(saturation - 1) > 0.001 {
            out = out.applyingFilter("CIColorControls", parameters: [
                kCIInputContrastKey: contrast,
                kCIInputSaturationKey: saturation,
                kCIInputBrightnessKey: 0
            ])
        }

        let temperature = layer.temperature.at(t)
        let tint = layer.tint.at(t)
        if abs(temperature) > 0.01 || abs(tint) > 0.01 {
            out = out.applyingFilter("CITemperatureAndTint", parameters: [
                "inputNeutral": CIVector(x: CGFloat(6500 + temperature * 35), y: CGFloat(tint)),
                "inputTargetNeutral": CIVector(x: 6500, y: 0)
            ])
        }
        return out
    }

    /// Phone videos are stored sideways with a rotation flag; this turns that flag into an orientation.
    static func orientation(for t: CGAffineTransform) -> CGImagePropertyOrientation {
        let a = t.a.rounded(), b = t.b.rounded(), c = t.c.rounded(), d = t.d.rounded()
        if a == 0 && b == 1 && c == -1 && d == 0 { return .right }
        if a == 0 && b == -1 && c == 1 && d == 0 { return .left }
        if a == -1 && b == 0 && c == 0 && d == -1 { return .down }
        return .up
    }
}
