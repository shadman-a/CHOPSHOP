import Foundation
import Darwin

/// App-owned diagnostics only: no audio data, titles, URLs, or API credentials.
struct StemDiagnostics {
    let file: URL
    init(directory: URL) { file = directory.appendingPathComponent("stem-diagnostics.jsonl") }
    static var memory: [String: Double] {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return [:] }
        return ["residentMiB": Double(info.resident_size)/1048576, "footprintMiB": Double(info.phys_footprint)/1048576]
    }
    func record(_ event: String, fields: [String: Any] = [:]) {
        var row = fields
        row["event"] = event; row["time"] = Date().timeIntervalSince1970
        for (key, value) in Self.memory { row[key] = value }
        do {
            if let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 1_000_000 {
                try FileManager.default.removeItem(at: file)
            }
            if !FileManager.default.fileExists(atPath: file.path) { FileManager.default.createFile(atPath: file.path, contents: nil) }
            let handle = try FileHandle(forWritingTo: file)
            defer { try? handle.close() }
            try handle.seekToEnd()
            var data = try JSONSerialization.data(withJSONObject: row, options: [.sortedKeys])
            data.append(10)
            try handle.write(contentsOf: data)
            try handle.synchronize()
        } catch { /* Diagnostics must never stop audio processing. */ }
    }
}
