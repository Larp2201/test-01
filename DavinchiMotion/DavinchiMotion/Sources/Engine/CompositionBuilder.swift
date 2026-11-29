import AVFoundation
import CoreImage

enum BuildError: LocalizedError {
    case baseClip

    var errorDescription: String? { "Couldn't prepare the base video track." }
}

/// A tiny black clip that's stretched under every project, so the timeline always
/// has a video track (even if it only holds text and shapes).
enum BaseClip {
    static var url: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("davinchi-base-v1.mov")
    }

    static func ensure() async throws -> URL {
        let target = url
        if FileManager.default.fileExists(atPath: target.path) { return target }

        let temp = target.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".mov")
        let writer = try AVAssetWriter(outputURL: temp, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: 128,
            AVVideoHeightKey: 128
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        guard writer.canAdd(input) else { throw BuildError.baseClip }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? BuildError.baseClip }
        writer.startSession(atSourceTime: .zero)

        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, 128, 128, kCVPixelFormatType_32BGRA, nil, &buffer)
        guard let frame = buffer else { throw BuildError.baseClip }
        CVPixelBufferLockBaseAddress(frame, [])
        if let base = CVPixelBufferGetBaseAddress(frame) {
            memset(base, 0, CVPixelBufferGetDataSize(frame))
        }
        CVPixelBufferUnlockBaseAddress(frame, [])

        for i in 0..<30 {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(nanoseconds: 2_000_000)
            }
            _ = adaptor.append(frame, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: 30))
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: 30, timescale: 30))
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            writer.finishWriting { continuation.resume() }
        }
        guard writer.status == .completed else { throw writer.error ?? BuildError.baseClip }

        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: temp, to: target)
        return target
    }
}

struct BuiltComposition {
    let composition: AVMutableComposition
    let trackInfo: TrackInfo
    let duration: CMTime
    let renderSize: CGSize
    let frameDuration: CMTime

    func makeVideoComposition(source: FrameSource) -> AVMutableVideoComposition {
        let videoComposition = AVMutableVideoComposition()
        videoComposition.customVideoCompositorClass = LayerCompositor.self
        videoComposition.renderSize = renderSize
        videoComposition.frameDuration = frameDuration
        videoComposition.instructions = [
            CompositionInstruction(
                timeRange: CMTimeRange(start: .zero, duration: duration),
                trackIDs: Array(trackInfo.ids.values),
                source: source)
        ]
        return videoComposition
    }
}

/// Turns the project into an AVFoundation composition: one track per video layer,
/// placed at its timeline position, plus the black base track.
enum CompositionBuilder {
    static func build(project: Project, base: URL, renderScale: Double) async throws -> BuiltComposition {
        let composition = AVMutableComposition()
        let total = CMTime(seconds: project.duration, preferredTimescale: 600)

        let baseAsset = AVURLAsset(url: base)
        guard let baseTrack = try await baseAsset.loadTracks(withMediaType: .video).first,
              let baseCompTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw BuildError.baseClip }
        let baseRange = try await baseTrack.load(.timeRange)
        try baseCompTrack.insertTimeRange(baseRange, of: baseTrack, at: .zero)
        baseCompTrack.scaleTimeRange(CMTimeRange(start: .zero, duration: baseRange.duration), toDuration: total)

        var info = TrackInfo()
        for layer in project.layers where layer.kind == .video {
            guard let name = layer.media else { continue }
            do {
                let asset = AVURLAsset(url: Store.media(name))
                guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else { continue }
                let trackRange = try await videoTrack.load(.timeRange)
                let wanted = CMTimeRange(
                    start: CMTime(seconds: layer.sourceIn, preferredTimescale: 600),
                    duration: CMTime(seconds: layer.duration, preferredTimescale: 600))
                let range = wanted.intersection(trackRange)
                guard range.duration > .zero,
                      let compTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
                else { continue }

                let placeAt = CMTime(seconds: layer.start, preferredTimescale: 600)
                try compTrack.insertTimeRange(range, of: videoTrack, at: placeAt)
                info.ids[layer.id] = compTrack.trackID
                let transform = try await videoTrack.load(.preferredTransform)
                info.orientations[layer.id] = Renderer.orientation(for: transform)

                if !layer.muted,
                   let audioTrack = try await asset.loadTracks(withMediaType: .audio).first,
                   let compAudio = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
                    let audioRange = try await audioTrack.load(.timeRange)
                    let usable = range.intersection(audioRange)
                    if usable.duration > .zero {
                        try? compAudio.insertTimeRange(usable, of: audioTrack, at: placeAt)
                    }
                }
            } catch {
                continue
            }
        }

        let renderSize = CGSize(
            width: even(project.width * renderScale),
            height: even(project.height * renderScale))

        return BuiltComposition(
            composition: composition,
            trackInfo: info,
            duration: total,
            renderSize: renderSize,
            frameDuration: CMTime(value: 1, timescale: CMTimeScale(project.fps)))
    }

    private static func even(_ value: Double) -> Int {
        max(2, Int(value / 2) * 2)
    }
}
