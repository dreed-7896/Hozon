//
//  UIImage+File.swift
//  IDownloader
//
//  Created by Daniil Vinogradov on 04/11/2023.
//

import QuickLookThumbnailing
import UIKit

public extension UIImage {
    private enum IconStorage {
        @MainActor
        static let cache = NSCache<NSString, UIImage>()
    }

    @MainActor
    class func icon(forFileURL fileURL: URL, size: CGFloat = 44, scale: CGFloat? = nil, forcePlaceholder: Bool = false) -> UIImage {
        let scale = scale ?? UITraitCollection.current.displayScale
        let key = "\(fileURL.pathExtension)-\(size * scale)"
        if let icon = IconStorage.cache.object(forKey: key as NSString) {
            return icon
        }

        let uti = UTType(tag: fileURL.pathExtension, tagClass: UTTagClass.filenameExtension, conformingTo: nil)
        let mimetype = uti?.preferredMIMEType

        let category = mimetype.map { String($0.split(separator: "/")[0]) }

        let mod = (size * scale) / 512
        let size = CGSize(width: size * scale, height: size * scale)

        let renderer = UIGraphicsImageRenderer(size: size)
        let result = renderer.image { _ in

            UIImage(resource: .thumbnailBackground).draw(in: CGRect(origin: .zero, size: size))

            if fileURL.pathExtension.count < 8 {
                let textRect = CGRect(x: 0, y: 396 * mod, width: size.width, height: 61 * mod) // Position and size of text area
                let paragraphStyle = NSMutableParagraphStyle()
                paragraphStyle.alignment = .center

                let attributes: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: 51 * mod, weight: .regular),
                    .foregroundColor: UIColor(hex: "#BEBEC0") ?? .black,
                    .paragraphStyle: paragraphStyle
                ]
                (fileURL.pathExtension.uppercased() as NSString).draw(in: textRect, withAttributes: attributes)
            }

            print("Type: \(mimetype ?? "None") | Category: \(category ?? "None")")
            switch category {
            case "video":
                UIImage(resource: .thumbnailVideo).draw(in: CGRect(origin: .zero, size: size))
            case "audio":
                UIImage(resource: .thumbnailAudio).draw(in: CGRect(origin: .zero, size: size))
            case "image":
                UIImage(resource: .thumbnailPhoto).draw(in: CGRect(origin: .zero, size: size))
            case "text", "font", "model":
                UIImage(resource: .thumbnailDocument).draw(in: CGRect(origin: .zero, size: size))
            default:
                let ext = fileURL.pathExtension.lowercased()
                if ext == "7z" || ext == "rar" || ext == "zip" {
                    UIImage(resource: .thumbnailArchive).draw(in: CGRect(origin: .zero, size: size))
                }
                if ext == "torrent" {
                    UIImage(resource: .thumbnailTorrent).draw(in: CGRect(origin: .zero, size: size))
                }
            }
            UIImage(resource: .thumbnailForeground).draw(in: CGRect(origin: .zero, size: size))
        }
        IconStorage.cache.setObject(result, forKey: key as NSString)
        return result
    }
}
