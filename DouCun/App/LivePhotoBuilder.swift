import Foundation
@preconcurrency import AVFoundation
import CoreMedia
import ImageIO
import UniformTypeIdentifiers

/// Temporary, matching resources. Keep both until the Photos transaction finishes,
/// then remove both with TransferFiles.remove. The input files remain untouched.
struct LivePhotoResources: Sendable {
    let photoURL: URL
    let videoURL: URL
    let assetIdentifier: String
}

private enum LivePhotoBuildError: LocalizedError {
    case invalidInput, unsupportedVideo, invalidPhoto, cannotEncode, invalidPair, timedOut

    var errorDescription: String? {
        switch self {
        case .invalidInput: return "实况照片需要有效的静态图片和真实配套视频。"
        case .unsupportedVideo: return "配套视频无法解码、受到保护，或超过实况处理范围。"
        case .invalidPhoto: return "无法生成实况照片的静态图片。"
        case .cannotEncode: return "无法生成带配对元数据的实况视频。"
        case .invalidPair: return "实况照片的资源标识或时间标记校验失败。"
        case .timedOut: return "实况照片视频处理超时，请稍后重试。"
        }
    }
}

/// Prepares an Apple Live Photo, never inventing motion from a static image.
///
/// The caller must associate the correct real motion clip with the image. The
/// builder trims at most three seconds around that clip's midpoint, encodes an
/// upright H.264 MOV, writes matching JPEG/QuickTime identifiers and a timed
/// still-image marker, then reopens both outputs to verify those identifiers.
/// No Photos permission or library read is needed here; Photos acceptance is a
/// separate integration check, not implied by successful resource preparation.
/// All media decoding/writing runs off MainActor. Compatible with iOS 16.
enum LivePhotoBuilder {
    static func failureStage(_ error: Error) -> String {
        switch error as? LivePhotoBuildError {
        case .invalidPhoto, .invalidPair: return "实况配对校验失败"
        default: return "实况转码失败"
        }
    }

    static func prepare(photoURL: URL, videoURL: URL, attempt: Int = 1, framePoster: Bool = false) async throws -> LivePhotoResources {
        let operation = LivePhotoEncodingOperation(photoURL: photoURL, videoURL: videoURL, attempt: attempt, framePoster: framePoster)
        return try await withTaskCancellationHandler {
            let resources = try await operation.run()
            do {
                try Task.checkCancellation()
                try await validate(resources)
                try Task.checkCancellation()
                return resources
            } catch {
                TransferFiles.remove(resources.photoURL)
                TransferFiles.remove(resources.videoURL)
                throw error
            }
        } onCancel: {
            operation.cancel()
        }
    }

    /// Read back actual file metadata instead of assuming the writer accepted it.
    private static func validate(_ resources: LivePhotoResources) async throws {
        guard let source = CGImageSourceCreateWithURL(resources.photoURL as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let maker = properties[kCGImagePropertyMakerAppleDictionary] as? [String: Any],
              maker["17"] as? String == resources.assetIdentifier else {
            throw LivePhotoBuildError.invalidPair
        }
        let asset = AVURLAsset(url: resources.videoURL)
        let playable = try await asset.load(.isPlayable)
        let protected = try await asset.load(.hasProtectedContent)
        let duration = try await asset.load(.duration)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let metadata = try await asset.load(.metadata)
        guard playable, !protected, !tracks.isEmpty, duration.isNumeric,
              duration.seconds > 0, duration.seconds <= 3.1 else {
            throw LivePhotoBuildError.invalidPair
        }
        let identifierItems = AVMetadataItem.metadataItems(from: metadata,
            withKey: "com.apple.quicktime.content.identifier", keySpace: .quickTimeMetadata)
        var matchingIdentifier = false
        for item in identifierItems {
            if try await item.load(.stringValue) == resources.assetIdentifier { matchingIdentifier = true }
        }
        guard matchingIdentifier else { throw LivePhotoBuildError.invalidPair }
        try Task.checkCancellation()

        let metadataTracks = try await asset.loadTracks(withMediaType: .metadata)
        var hasValidMarker = false
        for track in metadataTracks {
            try Task.checkCancellation()
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            guard reader.canAdd(output) else { continue }
            reader.add(output)
            let adaptor = AVAssetReaderOutputMetadataAdaptor(assetReaderTrackOutput: output)
            guard reader.startReading() else { throw reader.error ?? LivePhotoBuildError.invalidPair }
            defer { reader.cancelReading() }
            // This file is our bounded three-second output, nevertheless cap groups.
            for _ in 0..<32 {
                try Task.checkCancellation()
                guard let group = adaptor.nextTimedMetadataGroup() else { break }
                let start = group.timeRange.start
                let markerDuration = group.timeRange.duration
                guard start.isNumeric, markerDuration.isNumeric, start.seconds >= 0,
                      start.seconds < duration.seconds, markerDuration.seconds > 0 else { continue }
                for item in group.items {
                    let key = item.key as? String
                    let isStillMarker = item.identifier?.rawValue == "mdta/com.apple.quicktime.still-image-time" ||
                        (item.keySpace == .quickTimeMetadata && key == "com.apple.quicktime.still-image-time")
                    if isStillMarker, item.dataType == (kCMMetadataBaseDataType_SInt8 as String),
                       let value = try await item.load(.numberValue), value.intValue == 0 {
                        hasValidMarker = true
                    }
                }
            }
            if reader.status == .failed { throw reader.error ?? LivePhotoBuildError.invalidPair }
        }
        guard hasValidMarker else { throw LivePhotoBuildError.invalidPair }
    }
}

/// The queue owns all reader/writer/continuation state. The lock protects only the
/// cancellation bit, so cancellation can interrupt a busy drain loop immediately.
private final class LivePhotoEncodingOperation: @unchecked Sendable {
    private struct SourceDescription {
        let asset: AVURLAsset
        let video: AVAssetTrack
        let audio: AVAssetTrack?
        let audioRange: CMTimeRange?
        let selection: CMTimeRange
        let sourceSize: CGSize
        let sourceTransform: CGAffineTransform
        let framesPerSecond: Int32
        let passthrough: CMFormatDescription?
        // Keep the still and the timed QuickTime metadata on the same frame.
        var posterTime: CMTime {
            let count = max(1, Int(floor(selection.duration.seconds * Double(framesPerSecond))))
            return CMTime(value: Int64(count / 2), timescale: framesPerSecond)
        }
    }

    private let inputPhoto: URL
    private let inputVideo: URL
    private let identifier = UUID().uuidString
    private let queue = DispatchQueue(label: "com.personal.DouCun.live-photo-encoder", qos: .userInitiated)
    private let cancellationLock = NSLock()
    private var cancellationRequested = false

    // Access only on queue.
    private var continuation: CheckedContinuation<LivePhotoResources, Error>?
    private var reader: AVAssetReader?
    private var writer: AVAssetWriter?
    private var createdFiles: [URL] = []
    private var photoOutputURL: URL?
    private var videoOutputURL: URL?
    private var remainingInputs = 0
    private var completedInputs = Set<ObjectIdentifier>()
    private var encodedFrames = 0
    private var firstVideoPTS: CMTime?
    private var lastVideoPTS: CMTime?
    private var duration = CMTime.zero
    private var settled = false
    private var watchdog: DispatchWorkItem?

    private let attempt: Int
    private let framePoster: Bool
    init(photoURL: URL, videoURL: URL, attempt: Int, framePoster: Bool) {
        self.framePoster = framePoster
        inputPhoto = photoURL
        inputVideo = videoURL
        self.attempt = attempt
    }

    private var isCancelled: Bool {
        cancellationLock.lock(); defer { cancellationLock.unlock() }
        return cancellationRequested
    }

    private func checkCancellation() throws {
        if isCancelled || Task.isCancelled { throw CancellationError() }
    }

    func cancel() {
        cancellationLock.lock(); cancellationRequested = true; cancellationLock.unlock()
        queue.async { [self] in
            if continuation != nil { fail(CancellationError()) }
        }
    }

    func run() async throws -> LivePhotoResources {
        try checkCancellation()
        guard inputPhoto.isFileURL, inputVideo.isFileURL else { throw LivePhotoBuildError.invalidInput }
        let photoSize = try inputPhoto.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        let videoSize = try inputVideo.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard photoSize.isRegularFile == true, videoSize.isRegularFile == true,
              let photoBytes = photoSize.fileSize, photoBytes > 0, photoBytes <= 30 * 1024 * 1024,
              let videoBytes = videoSize.fileSize, videoBytes > 0, videoBytes <= 500 * 1024 * 1024 else {
            throw LivePhotoBuildError.invalidInput
        }
        let asset = AVURLAsset(url: inputVideo)
        let playable = try await asset.load(.isPlayable)
        let protected = try await asset.load(.hasProtectedContent)
        let assetDuration = try await asset.load(.duration)
        let videos = try await asset.loadTracks(withMediaType: .video)
        try checkCancellation()
        guard playable, !protected, assetDuration.isNumeric,
              assetDuration.seconds.isFinite, assetDuration.seconds >= 0.1,
              assetDuration.seconds <= 300, let video = videos.first else {
            throw LivePhotoBuildError.unsupportedVideo
        }
        let size = try await video.load(.naturalSize)
        let transform = try await video.load(.preferredTransform)
        let trackRange = try await video.load(.timeRange)
        let nominalRate = try await video.load(.nominalFrameRate)
        try checkCancellation()
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0,
              size.width <= 16384, size.height <= 16384,
              size.width * size.height <= 80_000_000,
              [transform.a, transform.b, transform.c, transform.d, transform.tx, transform.ty].allSatisfy(\.isFinite),
              abs(transform.a * transform.d - transform.b * transform.c) > 0.001 else {
            throw LivePhotoBuildError.unsupportedVideo
        }
        let available = CMTimeRangeGetIntersection(trackRange, otherRange: CMTimeRange(start: .zero, duration: assetDuration))
        guard available.isValid, available.duration.isNumeric, available.duration.seconds >= 0.1 else {
            throw LivePhotoBuildError.unsupportedVideo
        }
        let clipSeconds = min(3, available.duration.seconds)
        let selection = available.duration.seconds <= 3 ? available : CMTimeRange(
            start: CMTimeAdd(available.start, CMTime(seconds: (available.duration.seconds - clipSeconds) / 2, preferredTimescale: 60000)),
            duration: CMTime(seconds: clipSeconds, preferredTimescale: 60000))
        let fps: Int32 = nominalRate.isFinite && nominalRate > 0 ? Int32(min(30, max(1, nominalRate.rounded()))) : 30
        // Audio is optional. Only the matching time intersection is retained; no
        // unrelated album soundtrack is ever substituted for missing motion.
        let audio = attempt == 3 ? nil : (try? await asset.loadTracks(withMediaType: .audio))?.first
        let audioRange: CMTimeRange?
        if let audio { audioRange = try? await audio.load(.timeRange) } else { audioRange = nil }
        try checkCancellation()
        // The final attempt can rebuild just the metadata on an intact short AVC track.
        // Never splice compressed frames at the midpoint of a longer recording.
        var passthrough: CMFormatDescription?
        if attempt == 3, trackRange.start == .zero, trackRange.duration == selection.duration,
           selection.start == .zero, max(size.width, size.height) <= 1920,
           let formats = try? await video.load(.formatDescriptions), formats.count == 1,
           CMFormatDescriptionGetMediaSubType(formats[0]) == kCMVideoCodecType_H264 {
            passthrough = formats[0]
        }
        let source = SourceDescription(asset: asset, video: video, audio: audio, audioRange: audioRange,
                                       selection: selection, sourceSize: size, sourceTransform: transform,
                                       framesPerSecond: attempt == 1 ? fps : 24, passthrough: passthrough)
        return try await withCheckedThrowingContinuation { pending in
            queue.async { [self] in
                continuation = pending
                do { try checkCancellation(); try start(source) }
                catch { fail(error) }
            }
        }
    }

    private func stillImage() throws -> CGImage {
        try checkCancellation()
        guard let source = CGImageSourceCreateWithURL(inputPhoto as CFURL,
                    [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
              let height = properties[kCGImagePropertyPixelHeight] as? NSNumber,
              width.doubleValue > 0, height.doubleValue > 0,
              width.doubleValue * height.doubleValue <= 60_000_000,
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: attempt == 1 ? 4096 : 1920,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary),
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: thumbnail.width, height: thumbnail.height,
                    bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw LivePhotoBuildError.invalidPhoto
        }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: thumbnail.width, height: thumbnail.height))
        context.draw(thumbnail, in: CGRect(x: 0, y: 0, width: thumbnail.width, height: thumbnail.height))
        guard let image = context.makeImage() else { throw LivePhotoBuildError.invalidPhoto }
        return image
    }

    private func writePhoto(_ source: SourceDescription) throws -> URL {
        let image: CGImage
        if framePoster {
            let generator = AVAssetImageGenerator(asset: source.asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 1920, height: 1920)
            let tolerance = CMTime(value: 1, timescale: source.framesPerSecond)
            generator.requestedTimeToleranceBefore = tolerance
            generator.requestedTimeToleranceAfter = tolerance
            let time = CMTimeAdd(source.selection.start, source.posterTime)
            image = try generator.copyCGImage(at: time, actualTime: nil)
            try checkCancellation()
        } else {
            image = try stillImage()
        }
        let output = try TransferFiles.newURL(extension: "jpg")
        createdFiles.append(output)
        guard let destination = CGImageDestinationCreateWithURL(output as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw LivePhotoBuildError.invalidPhoto
        }
        // Apple MakerNote key 17 and the movie's content.identifier must match.
        // Do not copy location or other unrelated source metadata into exports.
        let metadata: [CFString: Any] = [
            kCGImagePropertyMakerAppleDictionary: ["17": identifier],
            kCGImagePropertyOrientation: 1,
            kCGImageDestinationLossyCompressionQuality: 0.96
        ]
        CGImageDestinationAddImage(destination, image, metadata as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw LivePhotoBuildError.invalidPhoto }
        try checkCancellation()
        return output
    }

    private func start(_ source: SourceDescription) throws {
        photoOutputURL = try autoreleasepool { try writePhoto(source) }
        let movieURL = try TransferFiles.newURL(extension: "mov")
        createdFiles.append(movieURL); videoOutputURL = movieURL
        duration = source.selection.duration
        let composition = AVMutableComposition()
        guard let picture = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw LivePhotoBuildError.cannotEncode
        }
        // Inserting at zero normalizes timestamps and forces decoder-assisted
        // trimming. A compressed passthrough cut could start between keyframes.
        try picture.insertTimeRange(source.selection, of: source.video, at: .zero)
        picture.preferredTransform = source.sourceTransform

        var sound: AVMutableCompositionTrack?
        if let original = source.audio, let audioRange = source.audioRange {
            let intersection = CMTimeRangeGetIntersection(audioRange, otherRange: source.selection)
            if intersection.isValid, intersection.duration.isNumeric, intersection.duration.seconds > 0,
               let destination = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
                do {
                    try destination.insertTimeRange(intersection, of: original,
                        at: CMTimeSubtract(intersection.start, source.selection.start))
                    sound = destination
                } catch { composition.removeTrack(destination) }
            }
        }
        let sourceRect = CGRect(origin: .zero, size: source.sourceSize).applying(source.sourceTransform)
        let upright = CGSize(width: abs(sourceRect.width), height: abs(sourceRect.height))
        guard upright.width.isFinite, upright.height.isFinite, upright.width > 0, upright.height > 0 else {
            throw LivePhotoBuildError.unsupportedVideo
        }
        let short: CGFloat = attempt == 1 ? 1080 : (attempt == 2 ? 720 : 480)
        let scale = min(1, short / min(upright.width, upright.height), (short * 16 / 9) / max(upright.width, upright.height))
        let render = CGSize(width: max(2, floor(upright.width * scale / 2) * 2),
                            height: max(2, floor(upright.height * scale / 2) * 2))
        let normalized = source.sourceTransform
            .concatenating(CGAffineTransform(translationX: -sourceRect.minX, y: -sourceRect.minY))
            .concatenating(CGAffineTransform(scaleX: render.width / upright.width, y: render.height / upright.height))
        let instructions = AVMutableVideoCompositionInstruction()
        instructions.timeRange = CMTimeRange(start: .zero, duration: duration)
        let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: picture)
        layer.setTransform(normalized, at: .zero)
        instructions.layerInstructions = [layer]
        let videoComposition = AVMutableVideoComposition()
        videoComposition.instructions = [instructions]
        videoComposition.renderSize = render
        videoComposition.frameDuration = CMTime(value: 1, timescale: source.framesPerSecond)

        let read = try AVAssetReader(asset: source.passthrough == nil ? composition : source.asset)
        let write = try AVAssetWriter(outputURL: movieURL, fileType: .mov)
        reader = read; writer = write
        read.timeRange = CMTimeRange(start: .zero, duration: duration)
        let videoOutput: AVAssetReaderOutput
        let videoInput: AVAssetWriterInput
        if let format = source.passthrough {
            videoOutput = AVAssetReaderTrackOutput(track: source.video, outputSettings: nil)
            videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: format)
            videoInput.transform = source.sourceTransform
        } else {
            let compositor = AVAssetReaderVideoCompositionOutput(videoTracks: [picture], videoSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
            ])
            compositor.videoComposition = videoComposition
            videoOutput = compositor
            let videoSettings: [String: Any] = [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: Int(render.width), AVVideoHeightKey: Int(render.height),
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: Int(min(16_000_000, max(2_000_000, render.width * render.height * 5))),
                    AVVideoProfileLevelKey: attempt == 1 ? AVVideoProfileLevelH264HighAutoLevel : AVVideoProfileLevelH264MainAutoLevel,
                    AVVideoMaxKeyFrameIntervalDurationKey: 1,
                    AVVideoAllowFrameReorderingKey: false
                ]
            ]
            guard write.canApply(outputSettings: videoSettings, forMediaType: .video) else { throw LivePhotoBuildError.cannotEncode }
            videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        }
        videoOutput.alwaysCopiesSampleData = false
        guard read.canAdd(videoOutput) else { throw LivePhotoBuildError.cannotEncode }
        read.add(videoOutput)
        videoInput.expectsMediaDataInRealTime = false
        guard write.canAdd(videoInput) else { throw LivePhotoBuildError.cannotEncode }
        write.add(videoInput)

        var audioOutput: AVAssetReaderAudioMixOutput?
        var audioInput: AVAssetWriterInput?
        if let sound {
            let output = AVAssetReaderAudioMixOutput(audioTracks: [sound], audioSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000,
                AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false, AVLinearPCMIsNonInterleaved: false
            ])
            output.alwaysCopiesSampleData = false
            let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 128000]
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: settings)
            input.expectsMediaDataInRealTime = false
            if read.canAdd(output), write.canApply(outputSettings: settings, forMediaType: .audio), write.canAdd(input) {
                read.add(output); write.add(input); audioOutput = output; audioInput = input
            }
        }
        let movieIdentifier = AVMutableMetadataItem()
        movieIdentifier.keySpace = .quickTimeMetadata
        movieIdentifier.key = "com.apple.quicktime.content.identifier" as NSString
        movieIdentifier.value = identifier as NSString
        movieIdentifier.dataType = kCMMetadataBaseDataType_UTF8 as String
        write.metadata = [movieIdentifier]

        let specification: [String: Any] = [
            kCMMetadataFormatDescriptionMetadataSpecificationKey_Identifier as String: "mdta/com.apple.quicktime.still-image-time",
            kCMMetadataFormatDescriptionMetadataSpecificationKey_DataType as String: kCMMetadataBaseDataType_SInt8 as String
        ]
        var description: CMFormatDescription?
        let status = CMMetadataFormatDescriptionCreateWithMetadataSpecifications(allocator: kCFAllocatorDefault,
            metadataType: kCMMetadataFormatType_Boxed, metadataSpecifications: [specification] as CFArray,
            formatDescriptionOut: &description)
        guard status == noErr, let description else { throw LivePhotoBuildError.cannotEncode }
        let metadataInput = AVAssetWriterInput(mediaType: .metadata, outputSettings: nil, sourceFormatHint: description)
        metadataInput.expectsMediaDataInRealTime = false
        guard write.canAdd(metadataInput) else { throw LivePhotoBuildError.cannotEncode }
        write.add(metadataInput)
        let adaptor = AVAssetWriterInputMetadataAdaptor(assetWriterInput: metadataInput)
        let marker = AVMutableMetadataItem()
        marker.keySpace = .quickTimeMetadata
        marker.key = "com.apple.quicktime.still-image-time" as NSString
        marker.value = NSNumber(value: Int8(0))
        marker.dataType = kCMMetadataBaseDataType_SInt8 as String
        let posterTime = source.posterTime
        let markerDuration = CMTimeMinimum(videoComposition.frameDuration, CMTimeSubtract(duration, posterTime))
        let markerGroup = AVTimedMetadataGroup(items: [marker], timeRange: CMTimeRange(start: posterTime, duration: markerDuration))

        try checkCancellation()
        guard write.startWriting() else { throw write.error ?? LivePhotoBuildError.cannotEncode }
        write.startSession(atSourceTime: .zero)
        guard read.startReading() else { throw read.error ?? LivePhotoBuildError.cannotEncode }
        remainingInputs = audioInput == nil ? 2 : 3
        let deadline = DispatchWorkItem { [weak self] in self?.fail(LivePhotoBuildError.timedOut) }
        watchdog = deadline
        queue.asyncAfter(deadline: .now() + 90, execute: deadline)

        metadataInput.requestMediaDataWhenReady(on: queue) { [weak self, weak metadataInput] in
            guard let self, let input = metadataInput, !self.settled,
                  !self.completedInputs.contains(ObjectIdentifier(input)) else { return }
            if self.isCancelled { self.fail(CancellationError()); return }
            guard input.isReadyForMoreMediaData else { return }
            guard adaptor.append(markerGroup) else { self.fail(self.writer?.error ?? LivePhotoBuildError.cannotEncode); return }
            self.complete(input)
        }
        videoInput.requestMediaDataWhenReady(on: queue) { [weak self, weak videoInput, weak videoOutput] in
            guard let self, let input = videoInput, let output = videoOutput else { return }
            self.drain(output: output, input: input, video: true, compressed: source.passthrough != nil)
        }
        if let input = audioInput, let output = audioOutput {
            input.requestMediaDataWhenReady(on: queue) { [weak self, weak input, weak output] in
                guard let self, let input, let output else { return }
                self.drain(output: output, input: input, video: false)
            }
        }
    }

    private func drain(output: AVAssetReaderOutput, input: AVAssetWriterInput, video: Bool, compressed: Bool = false) {
        guard !settled, !completedInputs.contains(ObjectIdentifier(input)) else { return }
        while input.isReadyForMoreMediaData {
            if isCancelled { fail(CancellationError()); return }
            guard writer?.status == .writing else { fail(writer?.error ?? LivePhotoBuildError.cannotEncode); return }
            let sample = autoreleasepool { output.copyNextSampleBuffer() }
            guard let sample else {
                if reader?.status == .failed || reader?.status == .cancelled {
                    fail(reader?.error ?? LivePhotoBuildError.cannotEncode)
                } else { complete(input) }
                return
            }
            let pts = CMSampleBufferGetPresentationTimeStamp(sample)
            guard pts.isNumeric, pts.seconds.isFinite, pts >= .zero else { fail(LivePhotoBuildError.cannotEncode); return }
            if pts >= duration { complete(input); return }
            if video {
                if !compressed, let lastVideoPTS, pts <= lastVideoPTS { fail(LivePhotoBuildError.cannotEncode); return }
                if firstVideoPTS == nil {
                    // The compositor starts at zero. Compressed AVC can have a short presentation delay.
                    guard abs(pts.seconds) < (compressed ? 0.25 : 0.001) else { fail(LivePhotoBuildError.cannotEncode); return }
                    firstVideoPTS = pts
                }
                lastVideoPTS = pts; encodedFrames += 1
            }
            guard input.append(sample) else { fail(writer?.error ?? LivePhotoBuildError.cannotEncode); return }
        }
    }

    private func complete(_ input: AVAssetWriterInput) {
        guard !settled, completedInputs.insert(ObjectIdentifier(input)).inserted else { return }
        input.markAsFinished()
        remainingInputs -= 1
        guard remainingInputs == 0 else { return }
        guard encodedFrames > 0, let writer else { fail(LivePhotoBuildError.cannotEncode); return }
        writer.endSession(atSourceTime: duration)
        writer.finishWriting { [self] in
            queue.async { [self] in
                guard !settled else { return }
                if isCancelled { fail(CancellationError()); return }
                guard writer.status == .completed, let photoOutputURL, let videoOutputURL else {
                    fail(writer.error ?? LivePhotoBuildError.cannotEncode); return
                }
                settled = true
                watchdog?.cancel(); watchdog = nil
                let result = LivePhotoResources(photoURL: photoOutputURL, videoURL: videoOutputURL, assetIdentifier: identifier)
                createdFiles = [] // Transfer ownership to prepare()/its caller.
                self.reader = nil; self.writer = nil
                let pending = continuation; continuation = nil
                pending?.resume(returning: result)
            }
        }
    }

    private func fail(_ error: Error) {
        guard !settled else { return }
        settled = true
        watchdog?.cancel(); watchdog = nil
        if reader?.status == .reading { reader?.cancelReading() }
        if writer?.status == .writing { writer?.cancelWriting() }
        reader = nil; writer = nil
        for file in createdFiles { TransferFiles.remove(file) }
        createdFiles = []
        let pending = continuation; continuation = nil
        pending?.resume(throwing: error)
    }
}

// The optional movie is built from local, already paired resources only.
enum LiveAlbumMovie {
    static let musicKey = "liveMovieAudio"
    static var musicURL: URL? {
        guard let name = UserDefaults.standard.string(forKey: musicKey),
              UUID(uuidString: String(name.prefix(36))) != nil, !name.contains("/") else { return nil }
        return folder.appendingPathComponent(name)
    }
    private static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LiveAlbumMusic", isDirectory: true)
    }

    static func choose(_ file: URL?) async throws {
        let old = musicURL
        let fm = FileManager.default
        if let file {
            let scoped = file.startAccessingSecurityScopedResource()
            defer { if scoped { file.stopAccessingSecurityScopedResource() } }
            let source = AVURLAsset(url: file)
            guard file.isFileURL, try await !source.load(.hasProtectedContent),
                  let audio = try await source.loadTracks(withMediaType: .audio).first,
                  try await audio.load(.timeRange).duration.seconds >= 0.2 else { throw LivePhotoBuildError.invalidInput }
            var dir = folder
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            var flags = URLResourceValues()
            flags.isExcludedFromBackup = true
            try dir.setResourceValues(flags)
            let dest = dir.appendingPathComponent(UUID().uuidString).appendingPathExtension(file.pathExtension)
            try fm.copyItem(at: file, to: dest)
            UserDefaults.standard.set(dest.lastPathComponent, forKey: musicKey)
        } else {
            UserDefaults.standard.removeObject(forKey: musicKey)
        }
        if let old { try? fm.removeItem(at: old) }
    }

    static func render(_ urls: [URL], music: URL?, to output: URL) async throws -> Int {
        let mix = AVMutableComposition()
        guard !urls.isEmpty, urls.count >= 2 || music != nil, let video = mix.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw LivePhotoBuildError.invalidInput }
        let layout = AVMutableVideoComposition()
        layout.frameDuration = CMTime(value: 1, timescale: 30)
        var steps: [AVMutableVideoCompositionInstruction] = []
        var cursor = CMTime.zero
        for url in urls {
            try Task.checkCancellation()
            let asset = AVURLAsset(url: url)
            guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw LivePhotoBuildError.invalidInput }
            let range = try await track.load(.timeRange)
            let size = try await track.load(.naturalSize)
            let rotation = try await track.load(.preferredTransform)
            let rect = CGRect(origin: .zero, size: size).applying(rotation).standardized
            guard range.duration.isNumeric, range.duration.seconds > 0, rect.width > 0, rect.height > 0 else { throw LivePhotoBuildError.invalidInput }
            if steps.isEmpty {
                layout.renderSize = rect.width == rect.height ? CGSize(width: 1080, height: 1080) :
                    (rect.width > rect.height ? CGSize(width: 1920, height: 1080) : CGSize(width: 1080, height: 1920))
            }
            let canvas = layout.renderSize
            let scale = min(canvas.width / rect.width, canvas.height / rect.height)
            let fit = CGAffineTransform(a: scale, b: 0, c: 0, d: scale,
                tx: canvas.width/2 - rect.midX*scale, ty: canvas.height/2 - rect.midY*scale)
            try video.insertTimeRange(range, of: track, at: cursor)
            let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: video)
            layer.setTransform(rotation.concatenating(fit), at: cursor)
            let step = AVMutableVideoCompositionInstruction()
            step.timeRange = CMTimeRange(start: cursor, duration: range.duration)
            step.layerInstructions = [layer]
            steps.append(step)
            cursor = CMTimeAdd(cursor, range.duration)
        }
        layout.instructions = steps
        if let music {
            let source = AVURLAsset(url: music)
            guard let audio = try await source.loadTracks(withMediaType: .audio).first,
                  let bed = mix.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
            else { throw LivePhotoBuildError.invalidInput }
            let range = try await audio.load(.timeRange)
            guard range.duration.isNumeric, range.duration.seconds >= 0.2 else { throw LivePhotoBuildError.invalidInput }
            var start = CMTime.zero
            while start < cursor {
                try Task.checkCancellation()
                let duration = CMTimeMinimum(range.duration, CMTimeSubtract(cursor, start))
                try bed.insertTimeRange(CMTimeRange(start: range.start, duration: duration), of: audio, at: start)
                start = CMTimeAdd(start, duration)
            }
        }
        guard let export = AVAssetExportSession(asset: mix, presetName: AVAssetExportPresetHighestQuality) else {
            throw LivePhotoBuildError.cannotEncode
        }
        export.outputURL = output
        export.outputFileType = .mp4
        export.videoComposition = layout
        try Task.checkCancellation()
        // cancelExport is the sole operation allowed from the cancellation handler.
        struct Cancellation: @unchecked Sendable { let session: AVAssetExportSession }
        let cancellation = Cancellation(session: export)
        await withTaskCancellationHandler {
            await export.export()
        } onCancel: { cancellation.session.cancelExport() }
        try Task.checkCancellation()
        guard export.status == .completed else { throw export.error ?? LivePhotoBuildError.cannotEncode }
        let saved = AVURLAsset(url: output)
        let duration = try await saved.load(.duration).seconds
        guard abs(duration - cursor.seconds) < 0.3, try await !saved.loadTracks(withMediaType: .video).isEmpty else {
            throw LivePhotoBuildError.cannotEncode
        }
        if music != nil, try await saved.loadTracks(withMediaType: .audio).isEmpty { throw LivePhotoBuildError.cannotEncode }
        return Int(duration.rounded())
    }
}
