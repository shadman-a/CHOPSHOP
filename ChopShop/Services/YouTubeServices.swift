import Foundation
import AVFoundation
@preconcurrency import YouTubeKit

actor YouTubeDiscoveryService {
    func video(_ id: String) async throws -> Video {
        var video = Video(id: id, title: "YouTube · \(id)", channel: "", thumbnail: URL(string: "https://i.ytimg.com/vi/\(id)/mqdefault.jpg"))
        var endpoint = URLComponents(string: "https://www.youtube.com/oembed")!
        endpoint.queryItems = [URLQueryItem(name: "url", value: "https://www.youtube.com/watch?v=\(id)"), URLQueryItem(name: "format", value: "json")]
        if let (data, _) = try? await URLSession.shared.data(from: endpoint.url!),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            video.title = object["title"] as? String ?? video.title
            video.channel = object["author_name"] as? String ?? ""
        }
        try Task.checkCancellation()
        return video
    }
    nonisolated static func videoID(_ text: String) -> String? {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)), let host = url.host?.lowercased() else { return nil }
        var id: String?
        if host == "youtu.be" { id = url.pathComponents.dropFirst().first }
        if ["youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com"].contains(host) {
            id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "v" }?.value
            if id == nil, ["shorts", "embed", "live"].contains(url.pathComponents.dropFirst().first ?? "") { id = url.pathComponents.last }
        }
        guard let id, id.count == 11, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { return nil }
        return id
    }
}

private struct YouTubePreparationTimeout: LocalizedError {
    var errorDescription: String? { "YouTube took too long to prepare this track. Try another upload, or retry later." }
}

/// A timeout must release the UI even when a dependency doesn't cooperate with task cancellation.
private final class AudioExtractionRequest: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<[YouTubeKit.Stream], Error>?
    private var continuation: CheckedContinuation<[YouTubeKit.Stream], Error>?
    private var worker: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    func run(_ id: String) async throws -> [YouTubeKit.Stream] {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let previous = lock.withLock { () -> Result<[YouTubeKit.Stream], Error>? in
                    if let result { return result }
                    self.continuation = continuation; return nil
                }
                if let previous { continuation.resume(with: previous); return }
                let worker = Task.detached(priority: .userInitiated) { [self] in
                    do { complete(.success(try await YouTube(videoID: id, methods: [.local]).audioStreams)) }
                    catch { complete(.failure(error)) }
                }
                let timer = Task.detached { [self] in
                    do { try await Task.sleep(for: .seconds(120)); complete(.failure(YouTubePreparationTimeout())) }
                    catch { }
                }
                lock.withLock {
                    if result != nil { worker.cancel(); timer.cancel() }
                    else { self.worker = worker; self.timer = timer }
                }
            }
        } onCancel: { self.complete(.failure(CancellationError())) }
    }
    private func complete(_ result: Result<[YouTubeKit.Stream], Error>) {
        let state = lock.withLock { () -> (CheckedContinuation<[YouTubeKit.Stream], Error>?, Task<Void, Never>?, Task<Void, Never>?)? in
            guard self.result == nil else { return nil }
            self.result = result
            let state = (continuation, worker, timer)
            continuation = nil; worker = nil; timer = nil
            return state
        }
        guard let (continuation, worker, timer) = state else { return }
        worker?.cancel(); timer?.cancel(); continuation?.resume(with: result)
    }
}

/// Native extraction only. Never enables YouTubeKit's optional remote fallback.
/// Authentication-gated and protected resources report errors; no credentials or DRM bypass.
actor YouTubeAudioImportService {
    private struct TransferFailure: Error {
        var retryable: Bool
        var message: String
    }
    private func log(_ event: String, fields: [String: String] = [:]) {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("youtube-diagnostics.jsonl")
        var row = fields; row["event"] = event; row["time"] = ISO8601DateFormatter().string(from: Date())
        do {
            if let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 100_000 { try FileManager.default.removeItem(at: file) }
            if !FileManager.default.fileExists(atPath: file.path) { FileManager.default.createFile(atPath: file.path, contents: nil) }
            let handle = try FileHandle(forWritingTo: file); defer { try? handle.close() }
            try handle.seekToEnd(); var data = try JSONSerialization.data(withJSONObject: row); data.append(10)
            try handle.write(contentsOf: data)
        } catch { }
    }
    private func logError(_ event: String, error: Error) {
        let ns = error as NSError
        let description = ns.localizedDescription.replacingOccurrences(of: #"https?://\S+"#, with: "[URL]", options: .regularExpression)
        log(event, fields: ["domain": ns.domain, "code": String(ns.code), "detail": String(description.prefix(500))])
    }
    private func extract(_ id: String) async throws -> [YouTubeKit.Stream] {
        try await AudioExtractionRequest().run(id)
    }
    func download(videoID: String, status: @Sendable @escaping (String) async -> Void = { _ in },
                  progress: @Sendable @escaping (Double?) async -> Void) async throws -> URL {
        guard videoID.count == 11, videoID.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }) else {
            throw AudioFailure("This YouTube link is invalid. Paste a video or song link.")
        }
        log("start")
        var last: Error = AudioFailure("No audio stream was found.")
        for attempt in 0..<3 {
            try Task.checkCancellation()
            await progress(nil)
            await status(attempt == 0 ? "Connecting to YouTube" : "Retrying YouTube (\(attempt + 1)/3)")
            log("extract_start", fields: ["attempt": String(attempt + 1)])
            do {
                // A fresh instance refreshes signed URLs and player responses on every retry.
                let streams = try await extract(videoID)
                log("extract_finished", fields: ["streams": String(streams.count)])
                let candidates = streams.filter { stream in
                    guard stream.includesAudioTrack, [.m4a, .mp4].contains(stream.fileExtension) else { return false }
                    if case .some(.mp4a(_)) = stream.audioCodec { return true }
                    return false
                }.sorted { lhs, rhs in
                    if lhs.includesVideoTrack != rhs.includesVideoTrack { return !lhs.includesVideoTrack }
                    return (lhs.bitrate ?? 0) > (rhs.bitrate ?? 0)
                }
                guard !candidates.isEmpty else { throw TransferFailure(retryable: true, message: "YouTube returned no playable audio for this track.") }
                for stream in candidates.prefix(3) {
                    try Task.checkCancellation()
                    do {
                        let delay = max(0, stream.availableAt.timeIntervalSinceNow)
                        await status(delay > 1 ? "YouTube is preparing audio (\(Int(delay.rounded(.up)))s)" : "Downloading audio")
                        log("candidate", fields: ["waitSeconds": String(delay), "videoIncluded": String(stream.includesVideoTrack)])
                        try await stream.waitUntilAvailable()
                        await status("Downloading audio")
                        let file = try await transfer(stream, status: status, progress: progress)
                        log("complete")
                        return file
                    } catch {
                        if Task.isCancelled { throw CancellationError() }
                        last = error; logError("transfer_failed", error: error)
                        if let failure = error as? TransferFailure, !failure.retryable { throw failure }
                    }
                }
                throw last
            } catch {
                if Task.isCancelled || (error as NSError).code == NSURLErrorCancelled { throw CancellationError() }
                last = error; logError("attempt_failed", error: error)
                if isPermanent(error) || attempt == 2 { throw readable(error) }
                try await Task.sleep(for: .seconds(attempt + 1))
            }
        }
        throw readable(last)
    }
    private func transfer(_ stream: YouTubeKit.Stream, status: @Sendable @escaping (String) async -> Void, progress: @Sendable @escaping (Double?) async -> Void) async throws -> URL {
        await progress(0)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 45
        configuration.timeoutIntervalForResource = 240
        var request = URLRequest(url: stream.url)
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        let expected = URLComponents(url: stream.url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "clen" })?.value.flatMap(Int64.init)
        if let expected, expected > 150_000_000 { throw TransferFailure(retryable: false, message: "This recording exceeds the 150 MB download limit.") }
        let delegate = DownloadProgressDelegate(expectedLength: expected, status: status, progress: progress)
        let temporary: URL, response: URLResponse
        do { (temporary, response) = try await delegate.download(request, configuration: configuration) }
        catch {
            if delegate.exceededLimit { throw TransferFailure(retryable: false, message: "This recording exceeds the 150 MB download limit.") }
            throw error
        }
        defer { try? FileManager.default.removeItem(at: temporary) }
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw TransferFailure(retryable: true, message: "The audio transfer was interrupted.") }
        log("response", fields: ["status": String(http.statusCode)])
        guard http.statusCode == 200 else {
            throw TransferFailure(retryable: [403, 408, 410, 429].contains(http.statusCode) || http.statusCode >= 500,
                                  message: "YouTube declined this download. Try again later or choose another upload.")
        }
        let size = (try FileManager.default.attributesOfItem(atPath: temporary.path)[.size] as? NSNumber)?.int64Value ?? 0
        guard size > 0, size <= 150_000_000 else { throw TransferFailure(retryable: false, message: "The downloaded audio was empty or exceeded 150 MB.") }
        let type = http.mimeType?.lowercased() ?? ""
        guard !type.contains("text"), !type.contains("json") else { throw TransferFailure(retryable: true, message: "YouTube returned a page instead of audio. Please retry.") }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + (stream.includesVideoTrack ? ".mp4" : ".m4a"))
        try FileManager.default.moveItem(at: temporary, to: url)
        do {
            let decoded = try AVAudioFile(forReading: url)
            guard decoded.length > 0 else { throw TransferFailure(retryable: true, message: "The downloaded track contained no audio.") }
            await progress(1)
            return url
        } catch { try? FileManager.default.removeItem(at: url); throw error }
    }
    private func isPermanent(_ error: Error) -> Bool {
        if error is YouTubePreparationTimeout { return true }
        if let failure = error as? TransferFailure { return !failure.retryable }
        if let youtube = error as? YouTubeKitError {
            return [.videoUnavailable, .videoPrivate, .videoAgeRestricted, .membersOnly, .videoRegionBlocked, .liveStreamError, .recordingUnavailable].contains(youtube)
        }
        if let url = error as? URLError { return [.notConnectedToInternet, .internationalRoamingOff, .dataNotAllowed].contains(url.code) }
        return false
    }
    private func readable(_ error: Error) -> AudioFailure {
        if error is YouTubePreparationTimeout { return AudioFailure(error.localizedDescription) }
        if let failure = error as? TransferFailure { return AudioFailure(failure.message) }
        if let youtube = error as? YouTubeKitError {
            switch youtube {
            case .videoPrivate, .membersOnly, .videoAgeRestricted: return AudioFailure("This video requires a YouTube account or membership. Choose a public upload or import an audio file.")
            case .videoUnavailable, .videoRegionBlocked, .recordingUnavailable: return AudioFailure("This track is unavailable or restricted in your region. Try a different upload.")
            case .liveStreamError: return AudioFailure("Live streams cannot be added. Try a finished recording.")
            default: break
            }
        }
        if let network = error as? URLError {
            return AudioFailure(network.code == .notConnectedToInternet ? "You're offline. Connect to the internet and retry the download." : "The connection to YouTube failed. Check your connection and retry.")
        }
        return AudioFailure("YouTube changed or rejected its audio response. We retried with fresh links. Try another upload, or retry this track later.")
    }
}

/// URLSession streams straight to disk. Avoid per-byte async iteration for multi-megabyte audio.
private final class DownloadProgressDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let progress: @Sendable (Double?) async -> Void
    private let status: @Sendable (String) async -> Void
    private let expectedLength: Int64?
    private let lock = NSLock()
    private var lastUpdate: TimeInterval = 0
    private var overLimit = false
    private var cancelled = false
    private var finished = false
    private var continuation: CheckedContinuation<(URL, URLResponse), Error>?
    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    var exceededLimit: Bool { lock.withLock { overLimit } }
    init(expectedLength: Int64?, status: @escaping @Sendable (String) async -> Void,
         progress: @escaping @Sendable (Double?) async -> Void) {
        self.expectedLength = expectedLength; self.status = status; self.progress = progress
    }
    /// Own the delegate completion explicitly, moving the file before Foundation removes its temporary URL.
    func download(_ request: URLRequest, configuration: URLSessionConfiguration) async throws -> (URL, URLResponse) {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let transfer: URLSessionDownloadTask? = lock.withLock {
                    guard !cancelled else { finished = true; return nil }
                    self.continuation = continuation
                    let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
                    self.session = session
                    let task = session.downloadTask(with: request); self.task = task
                    return task
                }
                if let transfer { transfer.resume() } else { continuation.resume(throwing: CancellationError()) }
            }
        } onCancel: { self.cancel() }
    }
    private func cancel() {
        let task = lock.withLock { cancelled = true; return self.task }
        task?.cancel()
        _ = finish(.failure(CancellationError()))
    }
    @discardableResult private func finish(_ result: Result<(URL, URLResponse), Error>) -> Bool {
        let state: (CheckedContinuation<(URL, URLResponse), Error>, URLSession?)? = lock.withLock {
            guard !finished, let continuation else { return nil }
            finished = true; self.continuation = nil
            let session = self.session; self.session = nil; self.task = nil
            return (continuation, session)
        }
        guard let (continuation, session) = state else { return false }
        continuation.resume(with: result)
        session?.finishTasksAndInvalidate()
        return true
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let expected = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : (expectedLength ?? 0)
        if totalBytesWritten > 150_000_000 || expected > 150_000_000 {
            lock.withLock { overLimit = true }; downloadTask.cancel(); return
        }
        let now = ProcessInfo.processInfo.systemUptime
        let report = lock.withLock { () -> Bool in
            guard !finished, now - lastUpdate > 0.2 else { return false }
            lastUpdate = now; return true
        }
        if report {
            let fraction: Double? = expected > 0 ? min(1, Double(totalBytesWritten) / Double(expected)) : nil
            let message = String(format: "Downloading audio · %.1f MB", Double(totalBytesWritten) / 1_000_000)
            Task { await status(message); await progress(fraction) }
        }
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let owned = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".download")
        do {
            guard let response = downloadTask.response else { throw AudioFailure("YouTube returned no download response.") }
            try FileManager.default.moveItem(at: location, to: owned)
            if !finish(.success((owned, response))) { try? FileManager.default.removeItem(at: owned) }
        } catch { finish(.failure(error)) }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { finish(.failure(error)) }
        else { finish(.failure(AudioFailure("The download ended without an audio file. Please retry."))) }
    }
}
