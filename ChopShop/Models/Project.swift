import Foundation
import SwiftData

struct FrameRegion: Codable, Equatable, Sendable {
    var start: Int64 = 0
    var end: Int64 = 0
    var count: Int64 { max(0, end - start) }
    func clamped(to frames: Int64) -> Self {
        let a = min(max(0, start), max(0, frames - 1))
        return Self(start: a, end: min(frames, max(a + 1, end)))
    }
    func chops(_ count: Int = 8) -> [Self] {
        guard count > 0, self.count >= count else { return [] }
        return (0..<count).map { i in
            Self(start: start + self.count * Int64(i) / Int64(count),
                 end: start + self.count * Int64(i + 1) / Int64(count))
        }
    }
}

struct Pad: Codable, Equatable, Sendable {
    var name: String
    var file: String?
    var region = FrameRegion()
    var pitch: Double = 0
    var reversed = false
    var volume: Float = 0.8
    var muted = false
    var loop = false
    var steps = Array(repeating: false, count: 16)
}

struct Video: Codable, Identifiable, Equatable, Sendable {
    var id: String
    var title: String
    var channel: String
    var thumbnail: URL?
}
struct Bookmark: Codable, Identifiable, Sendable {
    var id = UUID()
    var video: Video
    var seconds: Double
}
struct StemChannelSettings: Codable, Equatable, Sendable {
    var volume: Float = 1
    var muted = false
    var solo = false
}

struct Project: Codable, Sendable, Equatable {
    var id = UUID()
    var title = "Untitled track"
    var modified = Date()
    var source: String?
    var sourceFrames: Int64 = 0
    var selectedSource = "source"
    var stems: [String: String] = [:]
    var stemMix: [String: StemChannelSettings]?
    var selection = FrameRegion()
    var pads = (1...8).map { Pad(name: "Chop \($0)") }
    var bpm: Double = 90
    var bookmarks: [Bookmark] = []
    var recentVideos: [Video] = []
    var pitchSemitones: Double?
    var playbackRate: Double?
    var sourceURL: String?
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id && lhs.modified == rhs.modified }
    var activeFile: String? { selectedSource == "source" ? source : stems[selectedSource] }
}

@Model final class ProjectRecord {
    @Attribute(.unique) var id: UUID
    var title: String
    var modified: Date
    @Attribute(.externalStorage) var payload: Data
    init(project: Project) throws {
        id = project.id; title = project.title; modified = project.modified
        payload = try JSONEncoder().encode(project)
    }
}

@MainActor final class ProjectStore {
    let container: ModelContainer
    let root: URL
    init() throws {
        root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                          appropriateFor: nil, create: true).appendingPathComponent("CHOPSHOP", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        container = try ModelContainer(for: ProjectRecord.self)
    }
    func directory(_ id: UUID) throws -> URL {
        let url = root.appendingPathComponent(id.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    func save(_ project: Project) throws {
        let context = container.mainContext
        let id = project.id
        if let record = try context.fetch(FetchDescriptor<ProjectRecord>(predicate: #Predicate { $0.id == id })).first {
            record.title = project.title; record.modified = project.modified
            record.payload = try JSONEncoder().encode(project)
        } else { context.insert(try ProjectRecord(project: project)) }
        try context.save()
    }
    func projects() throws -> [ProjectRecord] {
        try container.mainContext.fetch(FetchDescriptor<ProjectRecord>(sortBy: [SortDescriptor(\.modified, order: .reverse)]))
    }
    func delete(_ record: ProjectRecord) throws {
        let directory = root.appendingPathComponent(record.id.uuidString)
        // Commit metadata removal before deleting files, so a save failure can't break a project.
        container.mainContext.delete(record)
        try container.mainContext.save()
        try FileManager.default.removeItem(at: directory)
    }
}
