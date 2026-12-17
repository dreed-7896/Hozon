//
//  GeneratedSubtitles.swift
//  Hozon
//
//  Subtitles made on the device from a video's speech (iOS 26 SpeechAnalyzer). The audio is read
//  with AVFoundation, transcribed with word timings, grouped into short readable cues and saved as
//  an .srt, so they load at once next time. Cues show up while the rest is still being made.
//

import AVFoundation
import Combine
import CryptoKit
import Foundation
import Speech

/// One subtitle on screen from `start` to `end` (seconds into the video).
struct SubtitleCue: Equatable, Sendable {
    var start: TimeInterval
    var end: TimeInterval
    var text: String
}

extension Array where Element == SubtitleCue {
    /// The cue showing at `time` (cues are sorted and don't overlap).
    func cue(at time: TimeInterval) -> SubtitleCue? {
        var low = 0, high = count - 1
        while low <= high {
            let mid = (low + high) / 2
            let cue = self[mid]
            if time < cue.start {
                high = mid - 1
            } else if time >= cue.end {
                low = mid + 1
            } else {
                return cue
            }
        }
        return nil
    }
}

// MARK: - SRT

enum SRT {
    static func encode(_ cues: [SubtitleCue]) -> String {
        cues.enumerated().map { index, cue in
            "\(index + 1)\n\(timestamp(cue.start)) --> \(timestamp(cue.end))\n\(cue.text)\n"
        }.joined(separator: "\n")
    }

    static func decode(_ text: String) -> [SubtitleCue] {
        var cues: [SubtitleCue] = []
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        for block in normalized.components(separatedBy: "\n\n") {
            let lines = block.split(separator: "\n").map(String.init)
            guard let timing = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let parts = lines[timing].components(separatedBy: "-->")
            guard parts.count == 2, let start = seconds(parts[0]), let end = seconds(parts[1]), end > start else { continue }
            let body = lines[(timing + 1)...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !body.isEmpty { cues.append(SubtitleCue(start: start, end: end, text: body)) }
        }
        return cues.sorted { $0.start < $1.start }
    }

    static func timestamp(_ time: TimeInterval) -> String {
        let milliseconds = Int((max(0, time) * 1000).rounded())
        return String(format: "%02d:%02d:%02d,%03d", milliseconds / 3_600_000, milliseconds / 60_000 % 60,
                      milliseconds / 1000 % 60, milliseconds % 1000)
    }

    private static func seconds(_ text: String) -> TimeInterval? {
        let parts = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".").split(separator: ":")
        guard parts.count == 3, let hours = Double(parts[0]), let minutes = Double(parts[1]), let seconds = Double(parts[2]) else { return nil }
        return hours * 3600 + minutes * 60 + seconds
    }
}

// MARK: - Job

/// Generated subtitles for one video: saved ones, or ones being made.
@MainActor
final class SubtitleJob: ObservableObject {
    enum State: Equatable {
        case none
        /// Getting the speech model ready (it may download the first time).
        case preparing
        case transcribing
        case finished
        case failed(String)
    }

    let fileURL: URL
    @Published fileprivate(set) var state: State = .none
    @Published fileprivate(set) var progress: Double = 0
    @Published fileprivate(set) var cues: [SubtitleCue] = []
    @Published fileprivate(set) var languageName: String?
    fileprivate var task: Task<Void, Never>?

    init(fileURL: URL) {
        self.fileURL = fileURL
    }

    var isRunning: Bool { state == .preparing || state == .transcribing }
    var hasSubtitles: Bool { !cues.isEmpty }

    /// New cues arrive in order; trims the previous cue so they never overlap.
    fileprivate func append(_ newCues: [SubtitleCue]) {
        guard let first = newCues.first else { return }
        if let last = cues.indices.last, cues[last].end > first.start {
            cues[last].end = max(cues[last].start + 0.3, first.start)
        }
        cues.append(contentsOf: newCues)
    }
}

// MARK: - Service

@MainActor
final class SubtitleGenerationService: ObservableObject {
    static let shared = SubtitleGenerationService()

    /// Languages the device can transcribe, the device's own first.
    @Published private(set) var languages: [Locale] = []
    private var jobs: [String: SubtitleJob] = [:]
    private var loadingLanguages = false

    private let directory: URL = {
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Subtitles", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    /// On-device transcription needs iOS 26.
    nonisolated static var isAvailable: Bool {
        if #available(iOS 26.0, *) { return true }
        return false
    }

    /// Saved videos whose audio AVFoundation can read.
    nonisolated static func canGenerate(for url: URL) -> Bool {
        url.isFileURL && ["mp4", "m4v", "mov", "3gp", "m4a", "mp3", "wav", "aac"].contains(url.pathExtension.lowercased())
    }

    func job(for url: URL) -> SubtitleJob {
        let key = url.standardizedFileURL.path
        if let job = jobs[key] { return job }
        let job = SubtitleJob(fileURL: url)
        if let saved = savedFile(for: url), let text = try? String(contentsOf: saved, encoding: .utf8) {
            job.cues = SRT.decode(text)
            job.languageName = Self.languageName(identifier: saved.deletingPathExtension().pathExtension)
            job.state = job.cues.isEmpty ? .none : .finished
        }
        jobs[key] = job
        return job
    }

    func loadLanguages() {
        guard languages.isEmpty, !loadingLanguages else { return }
        guard #available(iOS 26.0, *) else { return }
        loadingLanguages = true
        Task {
            let locales = await SpeechSubtitles.supportedLanguages()
            languages = locales
            loadingLanguages = false
        }
    }

    func generate(_ job: SubtitleJob, locale: Locale) {
        guard #available(iOS 26.0, *) else { return }
        job.task?.cancel()
        job.cues = []
        job.progress = 0
        job.state = .preparing
        job.languageName = Self.languageName(identifier: locale.identifier)
        let url = job.fileURL
        let destination = saveURL(for: url, locale: locale)
        job.task = Task { [weak self] in
            do {
                try await SpeechSubtitles.transcribe(
                    url, locale: locale,
                    onTranscribing: { job.state = .transcribing },
                    onProgress: { job.progress = $0 },
                    onCues: { job.append($0) }
                )
                job.progress = 1
                job.state = .finished
                self?.removeSaved(for: url)
                try? SRT.encode(job.cues).write(to: destination, atomically: true, encoding: .utf8)
            } catch is CancellationError {
                job.state = job.cues.isEmpty ? .none : .finished
            } catch {
                job.state = .failed(error.localizedDescription)
            }
            job.task = nil
        }
    }

    func cancel(_ job: SubtitleJob) {
        job.task?.cancel()
    }

    // MARK: Files

    /// Saved as `<file hash>.<locale>.srt`.
    private func key(for url: URL) -> String {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        let digest = SHA256.hash(data: Data("\(url.standardizedFileURL.path)|\(size)".utf8))
        return digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    private func saveURL(for url: URL, locale: Locale) -> URL {
        directory.appendingPathComponent("\(key(for: url)).\(locale.identifier).srt")
    }

    private func savedFile(for url: URL) -> URL? {
        let prefix = key(for: url) + "."
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return files.filter { $0.lastPathComponent.hasPrefix(prefix) && $0.pathExtension == "srt" }
            .max { modified($0) < modified($1) }
    }

    private func removeSaved(for url: URL) {
        let prefix = key(for: url) + "."
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.lastPathComponent.hasPrefix(prefix) { try? FileManager.default.removeItem(at: file) }
    }

    private func modified(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
    }

    nonisolated static func languageName(identifier: String) -> String {
        Locale.current.localizedString(forIdentifier: identifier) ?? identifier
    }
}

// MARK: - Transcription

@available(iOS 26.0, *)
enum SpeechSubtitles {
    enum Failure: LocalizedError {
        case unsupportedLanguage
        case noAudio
        case unreadable

        var errorDescription: String? {
            switch self {
            case .unsupportedLanguage: return "This language can't be transcribed on this device."
            case .noAudio: return "This video has no sound to transcribe."
            case .unreadable: return "This video's sound couldn't be read."
            }
        }
    }

    static func supportedLanguages() async -> [Locale] {
        let supported = await SpeechTranscriber.supportedLocales
        let current = await SpeechTranscriber.supportedLocale(equivalentTo: Locale.current)
        let names = Dictionary(supported.map { ($0.identifier, SubtitleGenerationService.languageName(identifier: $0.identifier)) },
                               uniquingKeysWith: { first, _ in first })
        var sorted = supported.sorted { (names[$0.identifier] ?? "") < (names[$1.identifier] ?? "") }
        if let current, let index = sorted.firstIndex(where: { $0.identifier == current.identifier }) {
            sorted.insert(sorted.remove(at: index), at: 0)
        }
        return sorted
    }

    static func transcribe(
        _ url: URL,
        locale: Locale,
        onTranscribing: @escaping @MainActor () -> Void,
        onProgress: @escaping @MainActor (Double) -> Void,
        onCues: @escaping @MainActor ([SubtitleCue]) -> Void
    ) async throws {
        guard let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else { throw Failure.unsupportedLanguage }
        await requestSpeechPermissionIfNeeded()

        let transcriber = SpeechTranscriber(locale: supported, transcriptionOptions: [], reportingOptions: [],
                                            attributeOptions: [.audioTimeRange])
        // The language model downloads the first time it's used.
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await request.downloadAndInstall()
        }
        try Task.checkCancellation()

        let fallback = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)
        var format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) ?? fallback
        if format?.commonFormat == .otherFormat { format = fallback }
        guard let format else { throw Failure.unreadable }
        let source = try await AudioSampleSource(url: url, format: format)
        await onTranscribing()

        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let collector = Task {
            for try await result in transcriber.results {
                let cues = SubtitleCueBuilder.cues(from: result)
                if !cues.isEmpty { await onCues(cues) }
            }
        }
        let input = AsyncStream<AnalyzerInput>(unfolding: { await source.next(onProgress: onProgress) })
        do {
            let lastSample = try await analyzer.analyzeSequence(input)
            if Task.isCancelled {
                await analyzer.cancelAndFinishNow()
                collector.cancel()
                throw CancellationError()
            }
            if let lastSample {
                try await analyzer.finalizeAndFinish(through: lastSample)
            } else {
                await analyzer.cancelAndFinishNow()
            }
        } catch {
            collector.cancel()
            throw error
        }
        try await collector.value
        try Task.checkCancellation()
    }

    /// Older speech APIs need the user's permission; ask once, and carry on whatever the answer.
    private static func requestSpeechPermissionIfNeeded() async {
        guard SFSpeechRecognizer.authorizationStatus() == .notDetermined else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            SFSpeechRecognizer.requestAuthorization { _ in continuation.resume() }
        }
    }
}

/// Reads a file's sound as PCM buffers in the analyzer's format, one at a time as the analyzer
/// asks for them (so a long film isn't held in memory).
@available(iOS 26.0, *)
private final class AudioSampleSource: @unchecked Sendable {
    let duration: Double
    private let reader: AVAssetReader
    private let output: AVAssetReaderAudioMixOutput
    private let format: AVAudioFormat
    private var reported = 0.0

    init(url: URL, format: AVAudioFormat) async throws {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw SpeechSubtitles.Failure.noAudio }
        let length = try? await asset.load(.duration)

        let sample: (bits: Int, float: Bool)
        switch format.commonFormat {
        case .pcmFormatFloat32: sample = (32, true)
        case .pcmFormatFloat64: sample = (64, true)
        case .pcmFormatInt32: sample = (32, false)
        default: sample = (16, false)
        }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: Int(format.channelCount),
            AVLinearPCMBitDepthKey: sample.bits,
            AVLinearPCMIsFloatKey: sample.float,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: !format.isInterleaved,
        ]
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderAudioMixOutput(audioTracks: [track], audioSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw SpeechSubtitles.Failure.unreadable }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? SpeechSubtitles.Failure.unreadable }
        self.reader = reader
        self.output = output
        self.format = format
        duration = length.map { $0.isNumeric ? $0.seconds : 0 } ?? 0
    }

    func next(onProgress: @MainActor (Double) -> Void) async -> AnalyzerInput? {
        if Task.isCancelled {
            reader.cancelReading()
            return nil
        }
        while reader.status == .reading, let sampleBuffer = output.copyNextSampleBuffer() {
            let frames = CMSampleBufferGetNumSamples(sampleBuffer)
            guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else { continue }
            buffer.frameLength = AVAudioFrameCount(frames)
            let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(sampleBuffer, at: 0, frameCount: Int32(frames),
                                                                      into: buffer.mutableAudioBufferList)
            guard status == noErr else { continue }
            if duration > 0 {
                let fraction = min(1, CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds / duration)
                if fraction - reported >= 0.005 {
                    reported = fraction
                    await onProgress(fraction)
                }
            }
            return AnalyzerInput(buffer: buffer)
        }
        return nil
    }
}

// MARK: - Cues

/// Groups transcribed words into short cues: a sentence or a breath at most, two lines, six seconds.
enum SubtitleCueBuilder {
    struct Word {
        var text: String
        var start: TimeInterval
        var end: TimeInterval
    }

    static let maxCharacters = 84
    static let maxDuration = 6.0

    @available(iOS 26.0, *)
    static func cues(from result: SpeechTranscriber.Result) -> [SubtitleCue] {
        let text = result.text
        let start = result.range.start.seconds
        let end = result.range.end.seconds
        var words: [Word] = []
        var timed = true
        for run in text.runs {
            let piece = String(text[run.range].characters)
            if let range = run.audioTimeRange, range.start.seconds.isFinite, range.end.seconds.isFinite {
                words.append(Word(text: piece, start: range.start.seconds, end: range.end.seconds))
            } else if !words.isEmpty {
                // Spaces and punctuation between words carry no time; they join the word before.
                words[words.count - 1].text += piece
            } else if !piece.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                timed = false
                words.append(Word(text: piece, start: start, end: start))
            }
        }
        // Without word timings, spread the phrase's time over its words by length.
        if !timed || words.isEmpty {
            guard start.isFinite, end.isFinite, end > start else { return [] }
            words = spread(String(text.characters), from: start, to: end)
        }
        return group(words)
    }

    static func spread(_ text: String, from start: TimeInterval, to end: TimeInterval) -> [Word] {
        let pieces = text.split(separator: " ", omittingEmptySubsequences: true).map { String($0) + " " }
        let total = Double(pieces.reduce(0) { $0 + $1.count })
        guard total > 0 else { return [] }
        var time = start
        return pieces.map { piece in
            let length = (end - start) * Double(piece.count) / total
            defer { time += length }
            return Word(text: piece, start: time, end: time + length)
        }
    }

    static func group(_ words: [Word]) -> [SubtitleCue] {
        var cues: [SubtitleCue] = []
        var text = ""
        var cueStart = 0.0
        var cueEnd = 0.0
        var hasWords = false

        func flush() {
            let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !line.isEmpty { cues.append(SubtitleCue(start: cueStart, end: max(cueEnd, cueStart + 0.8), text: line)) }
            text = ""
            hasWords = false
        }

        for word in words {
            if hasWords {
                let current = text.trimmingCharacters(in: .whitespaces)
                let pause = word.start - cueEnd > 0.9
                let tooLong = current.count + word.text.count > maxCharacters
                let tooSlow = word.end - cueStart > maxDuration
                let sentenceEnded = current.last.map { ".?!…".contains($0) } ?? false
                if pause || tooLong || tooSlow || (sentenceEnded && current.count > 24) { flush() }
            }
            if !hasWords {
                cueStart = word.start
                hasWords = true
            }
            text += word.text
            cueEnd = word.end
        }
        flush()

        // Let each cue stay a moment after its last word, without running into the next one.
        for index in cues.indices {
            let next = index + 1 < cues.count ? cues[index + 1].start : cues[index].end + 0.7
            cues[index].end = max(cues[index].end, min(cues[index].end + 0.7, next))
        }
        return cues
    }
}
