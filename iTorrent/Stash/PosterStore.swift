//
//  PosterStore.swift
//  Drift
//
//  The picture a site shows for its video (the player's poster or the page's og:image, whichever
//  is larger), saved when a download starts. It's the download's thumbnail in the list, the gallery and
//  Files, which is usually a better picture than a frame picked from the video.
//

import UIKit

final class PosterStore: @unchecked Sendable {
    static let shared = PosterStore()

    private let directory: URL = {
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FileDownloads", isDirectory: true)
            .appendingPathComponent("posters", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    private func file(for id: UUID) -> URL {
        directory.appendingPathComponent(id.uuidString).appendingPathExtension("jpg")
    }

    /// The saved poster of a download, if there is one.
    func posterFile(for id: UUID) -> URL? {
        let url = file(for: id)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// The poster of a downloaded file (Documents/Downloads/<download id>/<name>).
    func posterFile(forDownloadedFile url: URL) -> URL? {
        guard url.isFileURL, let id = UUID(uuidString: url.deletingLastPathComponent().lastPathComponent) else { return nil }
        return posterFile(for: id)
    }

    /// Downloads `poster` for download `id`, sending the page as the Referer.
    func fetch(_ poster: URL, for id: UUID, headers: [String: String]? = nil) {
        fetch([poster], for: id, headers: headers)
    }

    /// Saves the best of `candidates` (the video's poster, the page's og:image…) for download `id`:
    /// the largest one that isn't black or blank. Sends the page as the Referer.
    func fetch(_ candidates: [URL], for id: UUID, headers: [String: String]? = nil) {
        var seen = Set<URL>()
        let urls = candidates.filter { ["http", "https"].contains($0.scheme?.lowercased() ?? "") && seen.insert($0).inserted }
        guard !urls.isEmpty, posterFile(for: id) == nil else { return }
        let destination = file(for: id)
        Task.detached(priority: .utility) {
            var best: UIImage?
            for url in urls {
                var request = URLRequest(url: url, timeoutInterval: 20)
                for key in ["Referer", "User-Agent"] {
                    if let value = headers?[key] { request.setValue(value, forHTTPHeaderField: key) }
                }
                guard let result = try? await URLSession.shared.data(for: request),
                      (result.1 as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? true,
                      let image = UIImage(data: result.0), image.size.width >= 64, image.size.height >= 36,
                      !ThumbnailProvider.isMostlyDark(image) else { continue }
                if best.map({ Self.area(image) > Self.area($0) }) ?? true { best = image }
            }
            guard let best, let jpeg = Self.downscaled(best, maxSide: 1280).jpegData(compressionQuality: 0.88) else { return }
            try? jpeg.write(to: destination, options: .atomic)
            DispatchQueue.main.async {
                if let download = FileDownloadService.shared.downloads.first(where: { $0.id == id }) {
                    FileDownloadService.shared.updates.send(download)
                }
            }
        }
    }

    private static func area(_ image: UIImage) -> CGFloat {
        image.size.width * image.scale * image.size.height * image.scale
    }

    func remove(_ id: UUID) {
        try? FileManager.default.removeItem(at: file(for: id))
    }

    private static func downscaled(_ image: UIImage, maxSide: CGFloat) -> UIImage {
        let side = max(image.size.width, image.size.height)
        guard side > maxSide else { return image }
        let factor = maxSide / side
        let size = CGSize(width: (image.size.width * factor).rounded(), height: (image.size.height * factor).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
    }
}
