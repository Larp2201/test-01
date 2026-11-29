import AVFoundation
import CoreImage

/// One instruction covering the whole timeline. It carries the FrameSource the compositor reads.
final class CompositionInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    let timeRange: CMTimeRange
    let enablePostProcessing: Bool = false
    let containsTweening: Bool = true
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID: CMPersistentTrackID = kCMPersistentTrackID_Invalid
    let source: FrameSource

    init(timeRange: CMTimeRange, trackIDs: [CMPersistentTrackID], source: FrameSource) {
        self.timeRange = timeRange
        self.requiredSourceTrackIDs = trackIDs.map { NSNumber(value: $0) }
        self.source = source
        super.init()
    }
}

/// Custom video compositor: AVFoundation hands it the video frames for each moment,
/// and it draws every layer on top with Core Image. Used for both preview and export.
final class LayerCompositor: NSObject, AVVideoCompositing, @unchecked Sendable {
    private static let context = CIContext(options: [.cacheIntermediates: false])
    private static let outputColorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    let sourcePixelBufferAttributes: [String: any Sendable]? = [
        kCVPixelBufferPixelFormatTypeKey as String: [kCVPixelFormatType_32BGRA],
        kCVPixelBufferMetalCompatibilityKey as String: true
    ]

    let requiredPixelBufferAttributesForRenderContext: [String: any Sendable] = [
        kCVPixelBufferPixelFormatTypeKey as String: [kCVPixelFormatType_32BGRA],
        kCVPixelBufferMetalCompatibilityKey as String: true
    ]

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        autoreleasepool {
            guard let instruction = request.videoCompositionInstruction as? CompositionInstruction,
                  let output = request.renderContext.newPixelBuffer() else {
                request.finish(with: NSError(
                    domain: "DavinchiMotion",
                    code: -1,
                    userInfo: [NSLocalizedDescriptionKey: "The compositor couldn't start."]))
                return
            }

            let snapshot = instruction.source.snapshot
            let time = request.compositionTime.seconds

            let frame = Renderer.compose(snapshot, time: time) { layerID in
                guard let trackID = snapshot.trackInfo.ids[layerID],
                      let buffer = request.sourceFrame(byTrackID: trackID) else { return nil }
                return CIImage(cvPixelBuffer: buffer)
            }

            let size = request.renderContext.size
            let sx = size.width / max(snapshot.canvas.width, 1)
            let sy = size.height / max(snapshot.canvas.height, 1)
            let scaled = frame.transformed(by: CGAffineTransform(scaleX: sx, y: sy))

            LayerCompositor.context.render(
                scaled,
                to: output,
                bounds: CGRect(origin: .zero, size: size),
                colorSpace: LayerCompositor.outputColorSpace)
            request.finish(withComposedVideoFrame: output)
        }
    }

    func cancelAllPendingVideoCompositionRequests() {}
}
