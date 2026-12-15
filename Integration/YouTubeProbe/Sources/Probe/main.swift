import Foundation

/// Opt-in network integration check using the exact app services (linked source files).
@main struct Probe {
    static func main() async throws {
        let input = CommandLine.arguments.dropFirst().first ?? "https://www.youtube.com/watch?v=aqz-KE-bpKQ"
        guard let id = YouTubeDiscoveryService.videoID(input) else { throw AudioFailure("Pass a YouTube video URL.") }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("CHOPSHOP-check-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        print("Native extraction and audio download; no remote fallback. This may take several minutes.")
        let url = try await YouTubeAudioImportService().download(videoID: id) { _ in }
        defer { try? FileManager.default.removeItem(at: url) }
        let bytes = try FileManager.default.attributesOfItem(atPath: url.path)[.size] ?? 0
        print("Downloaded \(bytes) bytes. Converting to 44.1 kHz stereo WAV…")
        let (name, frames) = try await AudioImportService().importFile(url, directory: directory)
        let peaks = try await WaveformService().peaks(url: directory.appendingPathComponent(name))
        guard frames > 0, peaks.contains(where: { $0 > 0 }) else { throw AudioFailure("The imported recording is empty or silent.") }
        print("PASS: \(frames) canonical audio frames, \(peaks.count) waveform bins. Temporary test files removed on exit.")
    }
}
