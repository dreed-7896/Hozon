//
//  MediaTitle.swift
//  Hozon
//
//  A readable title from a release-style file name:
//  "The.Odyssey.2026.1080p.BluRay.x264.AAC5.1-[YTS.MX]" → "The Odyssey", "2026 · 1080p"
//  "Show.Name.S02E05.720p.WEB-DL" → "Show Name", "S02E05 · 720p"
//

import Foundation

enum MediaTitle {
    /// Release tags that end the title part of a file name.
    private static let tagPattern = #"(?<![A-Za-z0-9])(2160p|1440p|1080p|720p|576p|480p|360p|4k|uhd|hdr10?|hdr|dv|bluray|blu-ray|bdrip|brrip|bdremux|remux|web-?dl|webrip|web|hdtv|hdrip|dvdrip|dvdscr|dvd|hdcam|camrip|x264|x265|h ?264|h ?265|hevc|avc|xvid|divx|aac\d?|ac3|eac3|ddp?\d?|dts|truehd|atmos|flac|mp3|10bit|8bit|proper|repack|extended|unrated|imax|internal|limited|multi|dubbed|subbed|yts|yify|rarbg)(?![A-Za-z0-9])"#
    private static let episodePattern = #"(?<![A-Za-z0-9])[Ss](\d{1,2})[ ._-]?[Ee](\d{1,3})(?![0-9])"#
    private static let yearPattern = #"(?<![A-Za-z0-9])\(?((?:19|20)\d{2})\)?(?![A-Za-z0-9])"#
    private static let resolutionPattern = #"(?<![A-Za-z0-9])(2160p|1440p|1080p|720p|576p|480p|4k)(?![A-Za-z0-9])"#

    /// The title, and details like year, episode and resolution when the name has them.
    static func clean(_ raw: String) -> (title: String, detail: String?) {
        let name = normalized(raw)

        var cut = name.endIndex
        var details: [String] = []

        if let match = firstMatch(episodePattern, in: name) {
            cut = min(cut, match.range.lowerBound)
            let season = Int(match.groups[0]) ?? 0, episode = Int(match.groups[1]) ?? 0
            details.append(String(format: "S%02dE%02d", season, episode))
        }
        // A year counts only after some title (so "2012" or "1917" alone stay the title).
        if let match = firstMatch(yearPattern, in: name, afterStart: true) {
            if match.range.lowerBound < cut || details.isEmpty { details.insert(match.groups[0], at: 0) }
            cut = min(cut, match.range.lowerBound)
        }
        // Release tags end the title in release-style names ("Show.Name.WEB-DL"); in plain names
        // ("Clip From Web") a word like "web" is part of the title, unless a resolution says otherwise.
        let releaseStyle = !raw.contains(" ") || raw.filter({ $0 == "." }).count >= 3
        if releaseStyle || firstMatch(resolutionPattern, in: name) != nil,
           let match = firstMatch(tagPattern, in: name, afterStart: true) {
            cut = min(cut, match.range.lowerBound)
        }
        if let match = firstMatch(resolutionPattern, in: name) {
            details.append(match.groups[0].lowercased() == "4k" ? "4K" : match.groups[0].lowercased())
        }

        let title = String(name[..<cut]).trimmingCharacters(in: CharacterSet(charactersIn: " -–(.,"))
        guard !title.isEmpty else { return (raw, nil) }
        return (title, details.isEmpty ? nil : details.joined(separator: " · "))
    }

    /// What to call a video: the clean title, except that an episode keeps its number and its own
    /// name when the file has one ("Show.Name.S01E03.Tide.Pools.1080p" → "Show Name S01E03 · Tide Pools",
    /// "1080p"), so episodes of one show don't all read the same.
    static func display(_ raw: String) -> (title: String, detail: String?) {
        let cleaned = clean(raw)
        guard let episode = episode(in: raw), cleaned.title != raw else { return cleaned }
        let number = String(format: "S%02dE%02d", episode.season, episode.episode)
        var title = "\(cleaned.title) \(number)"
        if let name = episodeTitle(in: raw) { title += " · \(name)" }
        let rest = (cleaned.detail ?? "").components(separatedBy: " · ").filter { !$0.isEmpty && $0 != number }
        return (title, rest.isEmpty ? nil : rest.joined(separator: " · "))
    }

    /// Season and episode from a release-style name: "Show.Name.S02E05.720p" → (2, 5).
    static func episode(in raw: String) -> (season: Int, episode: Int)? {
        guard let match = firstMatch(episodePattern, in: raw),
              let season = Int(match.groups[0]), let episode = Int(match.groups[1]) else { return nil }
        return (season, episode)
    }

    /// The episode's own name, when the file has one after the episode number:
    /// "Show.Name.S01E03.Tide.Pools.1080p.WEB" → "Tide Pools".
    static func episodeTitle(in raw: String) -> String? {
        let name = normalized(raw)
        guard let match = firstMatch(episodePattern, in: name) else { return nil }
        var rest = String(name[match.range.upperBound...])
        if let tag = firstMatch(tagPattern, in: rest) { rest = String(rest[..<tag.range.lowerBound]) }
        if let year = firstMatch(yearPattern, in: rest) { rest = String(rest[..<year.range.lowerBound]) }
        let title = rest.trimmingCharacters(in: CharacterSet(charactersIn: " -–(.,"))
        guard title.count > 1, title.rangeOfCharacter(from: .letters) != nil else { return nil }
        return title
    }

    /// Brackets dropped; dots and underscores read as spaces.
    private static func normalized(_ raw: String) -> String {
        var name = raw.replacingOccurrences(of: #"\[[^\]]*\]"#, with: " ", options: .regularExpression)
        // Dots and underscores stand for spaces in release names.
        if !name.contains(" ") || name.filter({ $0 == "." }).count >= 3 {
            name = name.replacingOccurrences(of: ".", with: " ")
        }
        name = name.replacingOccurrences(of: "_", with: " ")
        return name.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    /// The first match; with `afterStart`, the first one that doesn't begin the name.
    private static func firstMatch(_ pattern: String, in text: String, afterStart: Bool = false) -> (range: Range<String.Index>, groups: [String])? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
        guard let match = matches.first(where: { !afterStart || $0.range.location > 0 }),
              let range = Range(match.range, in: text) else { return nil }
        let groups = (1..<max(match.numberOfRanges, 1)).map { index -> String in
            Range(match.range(at: index), in: text).map { String(text[$0]) } ?? ""
        }
        return (range, groups)
    }
}
