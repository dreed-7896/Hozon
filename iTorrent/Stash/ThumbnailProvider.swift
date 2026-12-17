//
//  ThumbnailProvider.swift
//  Stash
//
//  Thumbnails for files and videos. Every picture is made large enough to fill its tile (a 16:9
//  frame in a square tile needs a frame wider than the tile), so nothing is stretched and blurry.
//  Videos use the site's poster when it is sharp enough for the tile, else embedded cover art,
//  else the best of several frames from inside the video: bright, contrasty and sharp rather
//  than the first frame, which is often black, a fade or a title card. Results are kept on disk,
//  so they show at once next time.
//

import AVFoundation
import CryptoKit
import ImageIO
import QuickLookThumbnailing
import SwiftVLC
import UIKit
import UniformTypeIdentifiers

final class ThumbnailProvider: @unchecked Sendable {
    static let shared = ThumbnailProvider()

    private let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 300
        cache.totalCostLimit = 128 * 1024 * 1024
        return cache
    }()
    /// Limits concurrent decoding so scrolling a large gallery cannot exhaust memory.
    private let semaphore = AsyncSemaphore(limit: 3)

    private let diskDirectory: URL = {
        let url = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Thumbnails", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    static let videoExtensions: Set<String> = ["mp4", "m4v", "mov", "mkv", "avi", "webm", "flv", "wmv", "ts", "mts", "m2ts", "vob", "ogv", "mpeg", "mpg", "3gp"]
    static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "gif", "heic", "heif", "webp", "bmp", "tif", "tiff"]

    static func isVideo(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return videoExtensions.contains(ext) || UTType(filenameExtension: ext)?.conforms(to: .movie) == true
    }

    static func isImage(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return imageExtensions.contains(ext) || UTType(filenameExtension: ext)?.conforms(to: .image) == true
    }

    /// Changes when the file (or a video's poster) changes, and per tile size.
    private func key(_ url: URL, _ size: CGSize) -> NSString {
        func stamp(_ url: URL) -> String {
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            return "\(values?.contentModificationDate?.timeIntervalSince1970 ?? 0)|\(values?.fileSize ?? 0)"
        }
        var key = "v2|\(url.standardizedFileURL.path)|\(stamp(url))|\(Int(size.width))x\(Int(size.height))"
        if Self.isVideo(url), let poster = PosterStore.shared.posterFile(forDownloadedFile: url) {
            key += "|poster \(stamp(poster))"
        }
        return key as NSString
    }

    func cached(for url: URL, size: CGSize) -> UIImage? {
        cache.object(forKey: key(url, size))
    }

    /// A thumbnail that fills a tile of `size` points, or nil when the file has none.
    func thumbnail(for url: URL, size: CGSize, scale: CGFloat) async -> UIImage? {
        let cacheKey = key(url, size)
        if let image = cache.object(forKey: cacheKey) { return image }
        await semaphore.wait()
        defer { Task { await semaphore.signal() } }
        if Task.isCancelled { return nil }
        if let image = cache.object(forKey: cacheKey) { return image }
        if let image = readDisk(cacheKey) {
            remember(image, cacheKey)
            return image
        }

        // The tile in pixels; every source is sized to cover it.
        let target = CGSize(width: max(1, size.width * scale), height: max(1, size.height * scale))
        var image: UIImage?
        if Self.isVideo(url) {
            let poster = PosterStore.shared.posterFile(forDownloadedFile: url).flatMap { Self.downsampledImage(at: $0, toCover: target) }
            if let poster, Self.isSharp(poster, for: target) { image = poster }
            if image == nil, let art = await artwork(url), Self.isSharp(art, for: target) {
                image = Self.scaled(art, toCover: target)
            }
            if image == nil { image = await bestFrame(url, target: target) }
            // MKV, MPEG-TS (saved web streams), WebM and other formats AVFoundation can't open.
            if image == nil { image = await vlcFrame(url, target: target) }
            // A small poster is still better than nothing.
            if image == nil { image = poster }
            if image == nil { image = await quickLook(url, target: target, scale: scale) }
        } else if Self.isImage(url) {
            image = Self.downsampledImage(at: url, toCover: target)
            if image == nil { image = await quickLook(url, target: target, scale: scale) }
        } else {
            image = await quickLook(url, target: target, scale: scale)
        }
        if let image {
            remember(image, cacheKey)
            writeDisk(image, cacheKey)
        }
        return image
    }

    private func remember(_ image: UIImage, _ key: NSString) {
        let cost = Int(image.size.width * image.size.height * image.scale * image.scale * 4)
        cache.setObject(image, forKey: key, cost: cost)
    }

    // MARK: - Disk cache

    private func diskURL(_ key: NSString) -> URL {
        let digest = SHA256.hash(data: Data((key as String).utf8))
        let name = digest.map { String(format: "%02x", $0) }.joined()
        return diskDirectory.appendingPathComponent(name).appendingPathExtension("jpg")
    }

    private func readDisk(_ key: NSString) -> UIImage? {
        guard let image = UIImage(contentsOfFile: diskURL(key).path) else { return nil }
        // Decode now, off the main thread, so scrolling doesn't stutter.
        return image.preparingForDisplay() ?? image
    }

    private func writeDisk(_ image: UIImage, _ key: NSString) {
        guard let data = image.jpegData(compressionQuality: 0.88) else { return }
        try? data.write(to: diskURL(key), options: .atomic)
    }

    // MARK: - Sources

    private func quickLook(_ url: URL, target: CGSize, scale: CGFloat) async -> UIImage? {
        // QuickLook fits the picture inside the requested box; ask for a box the picture covers the tile from.
        let side = max(target.width, target.height) * 1.8 / max(scale, 1)
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: side, height: side), scale: scale,
                                                   representationTypes: .thumbnail)
        return await withCheckedContinuation { continuation in
            QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { representation, _ in
                continuation.resume(returning: representation?.uiImage)
            }
        }
    }

    /// Cover art embedded in the file (common for downloaded shows and music videos).
    private func artwork(_ url: URL) async -> UIImage? {
        let asset = AVURLAsset(url: url)
        guard let metadata = try? await asset.load(.commonMetadata) else { return nil }
        for item in AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: .commonIdentifierArtwork) {
            if let data = try? await item.load(.dataValue), let image = UIImage(data: data) { return image }
        }
        return nil
    }

    /// Where to look for a representative frame: past intros and fades, before credits.
    private static func sampleFractions(_ seconds: Double) -> [Double] {
        seconds < 8 ? [0.3, 0.5, 0.7] : [0.1, 0.2, 0.33, 0.45, 0.6]
    }

    /// Several frames through the video; keeps the one that looks best.
    private func bestFrame(_ url: URL, target: CGSize) async -> UIImage? {
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration), duration.isNumeric, duration.seconds > 0 else { return nil }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = await Self.frameSize(of: asset, toCover: target)
        // Frames near keyframes decode fast and are the sharpest.
        let tolerance = CMTime(seconds: 1.5, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance

        let seconds = duration.seconds
        var best: (image: CGImage, score: Double)?
        for fraction in Self.sampleFractions(seconds) {
            if Task.isCancelled { return nil }
            let time = CMTime(seconds: seconds * fraction, preferredTimescale: 600)
            guard let image = try? await generator.image(at: time).image else { continue }
            let score = Self.frameScore(image)
            if best == nil || score > best!.score { best = (image, score) }
        }
        if let best { return UIImage(cgImage: best.image) }
        // Some files report no seekable frames inside; the first frame is better than nothing.
        return (try? await generator.image(at: .zero).image).map { UIImage(cgImage: $0) }
    }

    /// The same frame choice, decoded by libVLC.
    private func vlcFrame(_ url: URL, target: CGSize) async -> UIImage? {
        guard let media = try? Media(url: url) else { return nil }
        _ = try? await media.parse(timeout: .seconds(8))
        let seconds = media.duration.map(Self.seconds) ?? 0
        var width = Int(max(target.width, target.height * 16 / 9).rounded(.up))
        if let track = media.tracks().first(where: { $0.type == .video }),
           let trackWidth = track.width, let trackHeight = track.height, trackWidth > 0, trackHeight > 0 {
            width = Int(Self.coverSize(for: CGSize(width: trackWidth, height: trackHeight), target: target).width)
        }
        let fractions: [Double] = seconds <= 0 ? [0] : seconds < 8 ? [0.3, 0.6] : [0.15, 0.3, 0.45, 0.6]
        var best: (image: UIImage, score: Double)?
        for fraction in fractions {
            if Task.isCancelled { return nil }
            let offset = Duration.milliseconds(Int64(max(0, seconds * fraction) * 1000))
            guard let data = try? await media.thumbnail(at: offset, width: width, height: 0, seekMode: .fast, timeout: .seconds(8)),
                  let image = UIImage(data: data), let cgImage = image.cgImage else { continue }
            let score = Self.frameScore(cgImage)
            if best == nil || score > best!.score { best = (image, score) }
        }
        return best?.image
    }

    private static func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }

    private let durations = NSCache<NSString, NSNumber>()

    /// Video length in seconds, from AVFoundation or, for other containers, libVLC.
    func duration(of url: URL) async -> Double? {
        let key = url.standardizedFileURL.path as NSString
        if let cached = durations.object(forKey: key) { return cached.doubleValue }
        var value: Double?
        if let time = try? await AVURLAsset(url: url).load(.duration), time.isNumeric, time.seconds > 0 {
            value = time.seconds
        } else if let media = try? Media(url: url) {
            _ = try? await media.parse(timeout: .seconds(8))
            value = media.duration.map(Self.seconds).flatMap { $0 > 0 ? $0 : nil }
        }
        if let value { durations.setObject(NSNumber(value: value), forKey: key) }
        return value
    }

    // MARK: - Sizing

    /// The size of `source` scaled down (never up) just enough to still cover `target`.
    static func coverSize(for source: CGSize, target: CGSize) -> CGSize {
        let factor = min(1, max(target.width / source.width, target.height / source.height))
        return CGSize(width: (source.width * factor).rounded(.up), height: (source.height * factor).rounded(.up))
    }

    /// The frame size that covers `target`, from the video track's displayed size.
    private static func frameSize(of asset: AVURLAsset, toCover target: CGSize) async -> CGSize {
        if let track = try? await asset.loadTracks(withMediaType: .video).first,
           let loaded = try? await track.load(.naturalSize, .preferredTransform) {
            let shown = loaded.0.applying(loaded.1)
            let size = CGSize(width: abs(shown.width), height: abs(shown.height))
            if size.width > 0, size.height > 0 { return coverSize(for: size, target: target) }
        }
        let side = max(target.width, target.height) * 1.8
        return CGSize(width: side, height: side)
    }

    /// Big enough to fill `target` without stretching more than a little.
    static func isSharp(_ image: UIImage, for target: CGSize) -> Bool {
        let width = image.size.width * image.scale, height = image.size.height * image.scale
        guard width > 0, height > 0 else { return false }
        return max(target.width / width, target.height / height) <= 1.25
    }

    /// An image file decoded straight to the size that covers `target` (sharp and light on memory).
    static func downsampledImage(at url: URL, toCover target: CGSize) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              var width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              var height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
              width > 0, height > 0 else { return nil }
        // EXIF orientations 5–8 are rotated a quarter turn.
        if let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue, orientation >= 5 {
            swap(&width, &height)
        }
        let cover = coverSize(for: CGSize(width: width, height: height), target: target)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, Int(max(cover.width, cover.height))),
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }

    /// `image` scaled down to cover `target`; unchanged when it is already small enough.
    static func scaled(_ image: UIImage, toCover target: CGSize) -> UIImage {
        let pixels = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        let size = coverSize(for: pixels, target: target)
        guard size.width < pixels.width else { return image }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
    }

    // MARK: - Image analysis

    static func isMostlyDark(_ image: UIImage) -> Bool {
        guard let cgImage = image.cgImage else { return false }
        let stats = luminance(cgImage)
        return stats.mean < 0.08 || stats.deviation < 0.03
    }

    /// Mean and standard deviation of luminance (0...1) over a 24×24 downsample.
    static func luminance(_ image: CGImage) -> (mean: Double, deviation: Double) {
        guard let values = grayscale(image, side: 24) else { return (1, 1) }
        let mean = values.reduce(0, +) / Double(values.count)
        let variance = values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(values.count)
        return (mean, variance.squareRoot())
    }

    /// How good a frame looks as a thumbnail: 0 for black, faded or flat frames, then higher for
    /// well-exposed, contrasty and sharp ones (blurry motion and soft fades score low).
    static func frameScore(_ image: CGImage) -> Double {
        let side = 48
        guard let values = grayscale(image, side: side) else { return 0 }
        let mean = values.reduce(0, +) / Double(values.count)
        let deviation = (values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(values.count)).squareRoot()
        guard mean > 0.07, deviation > 0.04 else { return 0 }
        // Sharpness: the average strength of edges (a Laplacian over the downsample).
        var edges = 0.0
        for y in 1..<(side - 1) {
            for x in 1..<(side - 1) {
                let center = values[y * side + x]
                let laplacian = 4 * center - values[(y - 1) * side + x] - values[(y + 1) * side + x]
                    - values[y * side + x - 1] - values[y * side + x + 1]
                edges += abs(laplacian)
            }
        }
        edges /= Double((side - 2) * (side - 2))
        let exposure = max(0.25, 1 - abs(mean - 0.45) * 1.4)
        return deviation * exposure * (0.6 + min(edges * 8, 1.4))
    }

    /// Luminance values (0...1) of `image` drawn at side × side.
    private static func grayscale(_ image: CGImage, side: Int) -> [Double]? {
        var pixels = [UInt8](repeating: 0, count: side * side)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                          bytesPerRow: side, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return nil }
        return pixels.map { Double($0) / 255 }
    }
}

/// A small counting semaphore for async code.
actor AsyncSemaphore {
    private var available: Int
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(limit: Int) { available = limit }

    func wait() async {
        if available > 0 { available -= 1; return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func signal() {
        if waiters.isEmpty { available += 1 } else { waiters.removeFirst().resume() }
    }
}
