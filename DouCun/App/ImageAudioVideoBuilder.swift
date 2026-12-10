import Foundation
import AVFoundation
import CoreVideo
import CoreGraphics

/// Creates a real H.264/AAC MP4 from a still and its page-provided audio.
/// All media is temporary; cancellation is propagated to the worker and exporter.
enum ImageAudioVideoBuilder {
    private final class Cancellation: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        func cancel() { lock.lock(); cancelled = true; lock.unlock() }
        func check() throws {
            lock.lock(); let value = cancelled; lock.unlock()
            if value { throw CancellationError() }
        }
    }

    static func prepare(photoURL: URL, audioURL: URL, track: ImageAudioTrack) async throws -> URL {
        let cancellation = Cancellation()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await Task.detached(priority: .utility) {
                try await build(photoURL: photoURL, audioURL: audioURL, track: track, cancellation: cancellation)
            }.value
        } onCancel: { cancellation.cancel() }
    }

    private static func build(photoURL: URL, audioURL: URL, track: ImageAudioTrack,
                              cancellation: Cancellation) async throws -> URL {
        try cancellation.check()
        try ImageSupport.validate(photoURL)
        guard let image = ImageSupport.thumbnail(photoURL, maximumPixels: 1920) else { throw DouCunError.invalidImage }
        let audio = AVURLAsset(url: audioURL)
        let protected = try await audio.load(.hasProtectedContent)
        let audioTracks = try await audio.loadTracks(withMediaType: .audio)
        let sourceDuration = try await audio.load(.duration).seconds
        guard !protected, let sourceAudio = audioTracks.first else {
            throw MediaOperationError(message: "取得的资源没有可用音轨，无法合成单图配乐视频。")
        }
        let selected: (start: Double, duration: Double)
        do { selected = try track.range(assetDuration: sourceDuration) }
        catch { throw MediaOperationError(message: "音轨时长或使用片段不可用，暂不能合成；单图配乐视频目前支持最长 10 分钟。") }
        guard selected.duration >= 0.1 else { throw MediaOperationError(message: "音轨过短，无法合成为可播放视频。") }
        let silent = try TransferFiles.newURL(extension: "mp4")
        let output = try TransferFiles.newURL(extension: "mp4")
        var delivered = false
        defer {
            TransferFiles.remove(silent)
            if !delivered { TransferFiles.remove(output) }
        }
        try render(image: image, duration: selected.duration, to: silent, cancellation: cancellation)
        try cancellation.check()
        let still = AVURLAsset(url: silent)
        guard let sourceVideo = try await still.loadTracks(withMediaType: .video).first else { throw DouCunError.invalidDownload }
        let composition = AVMutableComposition()
        guard let video = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let sound = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw DouCunError.invalidDownload
        }
        let duration = CMTime(seconds: selected.duration, preferredTimescale: 60000)
        try video.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: sourceVideo, at: .zero)
        try sound.insertTimeRange(CMTimeRange(start: CMTime(seconds: selected.start, preferredTimescale: 60000), duration: duration), of: sourceAudio, at: .zero)
        guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality),
              export.supportedFileTypes.contains(.mp4) else { throw DouCunError.invalidDownload }
        export.outputURL = output; export.outputFileType = .mp4; export.shouldOptimizeForNetworkUse = true
        defer { if export.status != .completed { export.cancelExport() } }
        try cancellation.check()
        export.exportAsynchronously {}
        let deadline = Date().addingTimeInterval(180)
        while [.unknown, .waiting, .exporting].contains(export.status) {
            try cancellation.check()
            guard Date() < deadline else { throw MediaOperationError(message: "配乐视频合成超时，可重试或仅保存图片。") }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        try cancellation.check()
        guard export.status == .completed else { throw export.error ?? DouCunError.invalidDownload }
        let result = AVURLAsset(url: output)
        let videoTracks = try await result.loadTracks(withMediaType: .video)
        let soundTracks = try await result.loadTracks(withMediaType: .audio)
        let resultDuration = try await result.load(.duration).seconds
        let size = Int64(try output.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        guard !videoTracks.isEmpty, !soundTracks.isEmpty, resultDuration.isFinite,
              abs(resultDuration - selected.duration) < 0.15, size > 0, size <= MediaValidation.maximumBytes else {
            throw MediaOperationError(message: "合成结果缺少画面、声音或时长不正确，尚未写入相册。")
        }
        try cancellation.check()
        delivered = true
        return output
    }

    private static func render(image: CGImage, duration: Double, to url: URL, cancellation: Cancellation) throws {
        let long = Double(max(image.width, image.height)), short = Double(min(image.width, image.height))
        let scale = min(1, 1920 / long, 1080 / short)
        let width = max(16, Int(Double(image.width) * scale) / 2 * 2)
        let height = max(16, Int(Double(image.height) * scale) / 2 * 2)
        var pixel: CVPixelBuffer?
        let attributes: [CFString: Any] = [kCVPixelBufferCGImageCompatibilityKey: true, kCVPixelBufferCGBitmapContextCompatibilityKey: true]
        guard CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32ARGB,
                                  attributes as CFDictionary, &pixel) == kCVReturnSuccess, let pixel else { throw DouCunError.invalidImage }
        CVPixelBufferLockBaseAddress(pixel, [])
        do {
            defer { CVPixelBufferUnlockBaseAddress(pixel, []) }
            guard let context = CGContext(data: CVPixelBufferGetBaseAddress(pixel), width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pixel), space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue) else { throw DouCunError.invalidImage }
            context.setFillColor(CGColor(gray: 0, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
            let fit = min(Double(width) / Double(image.width), Double(height) / Double(image.height))
            let w = Double(image.width) * fit, h = Double(image.height) * fit
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: (Double(width) - w) / 2, y: (Double(height) - h) / 2, width: w, height: h))
        }
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 1_500_000, AVVideoExpectedSourceFrameRateKey: 1,
                                               AVVideoMaxKeyFrameIntervalKey: 1]
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height
        ])
        guard writer.canAdd(input) else { throw DouCunError.invalidDownload }
        writer.add(input)
        defer { if writer.status != .completed { writer.cancelWriting() } }
        guard writer.startWriting() else { throw writer.error ?? DouCunError.invalidDownload }
        writer.startSession(atSourceTime: .zero)
        var times = (0..<Int(ceil(duration))).map(Double.init).filter { $0 < duration }
        let last = max(0, duration - 1.0 / 30)
        if last > (times.last ?? -1) { times.append(last) }
        let deadline = Date().addingTimeInterval(180)
        for time in times {
            try cancellation.check()
            while !input.isReadyForMoreMediaData {
                try cancellation.check()
                guard writer.status == .writing, Date() < deadline else { throw writer.error ?? DouCunError.invalidDownload }
                Thread.sleep(forTimeInterval: 0.005)
            }
            guard adaptor.append(pixel, withPresentationTime: CMTime(seconds: time, preferredTimescale: 60000)) else {
                throw writer.error ?? DouCunError.invalidDownload
            }
        }
        writer.endSession(atSourceTime: CMTime(seconds: duration, preferredTimescale: 60000))
        input.markAsFinished(); writer.finishWriting {}
        while writer.status == .writing {
            try cancellation.check()
            guard Date() < deadline else { throw MediaOperationError(message: "图片视频生成超时。") }
            Thread.sleep(forTimeInterval: 0.01)
        }
        try cancellation.check()
        guard writer.status == .completed else { throw writer.error ?? DouCunError.invalidDownload }
    }
}
