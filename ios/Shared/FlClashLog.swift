import Darwin
import Foundation

/// The log the iOS test builds keep in the App Group, one file per process
/// (`tunnel.log`, `app.log`) next to the cores' own (`tunnel-core.log`,
/// `app-core.log`), shared from the app's iOS page. Plain lines are kept unless
/// "No logs" is on; detailed ones only while "Detailed log" is on.
enum FlLog {
    private static let queue = DispatchQueue(label: "flclashx.log", qos: .utility)
    private static let lock = NSLock()
    private static var settings: (detailed: Bool, off: Bool)?
    /// Past this a file starts over, the previous part kept as `.1`.
    private static let limit: UInt64 = 2 << 20

    static var directory: URL? {
        FlClashShared.containerURL?.appendingPathComponent("logs", isDirectory: true)
    }

    static func url(_ name: String) -> URL? {
        directory?.appendingPathComponent(name)
    }

    /// The switches as last read; `refresh` makes the next line read them again.
    private static var current: (detailed: Bool, off: Bool) {
        lock.lock()
        defer { lock.unlock() }
        if let settings {
            return settings
        }
        let features = FeatureSettings.load()
        let loaded = (detailed: features.verboseLog && !features.noLogs, off: features.noLogs)
        settings = loaded
        return loaded
    }

    static func refresh() {
        lock.lock()
        settings = nil
        lock.unlock()
    }

    static var isDetailed: Bool { current.detailed }

    static var isOff: Bool { current.off }

    /// A line worth keeping in any case: a start, a stop, an error.
    static func info(_ file: String, _ message: String) {
        NSLog("FlClashX %@: %@", file, message)
        guard !current.off else { return }
        append(file, message)
    }

    /// A line for the detailed log only.
    static func debug(_ file: String, _ message: @autoclosure () -> String) {
        guard current.detailed else { return }
        let text = message()
        NSLog("FlClashX %@: %@", file, text)
        append(file, text)
    }

    private static func append(_ file: String, _ message: String) {
        let stamp = timestamp()
        let pid = ProcessInfo.processInfo.processIdentifier
        queue.async {
            guard let directory, let url = url("\(file).log") else { return }
            let line = "\(stamp) [\(pid)] \(message)\n"
            guard let data = line.data(using: .utf8) else { return }
            let manager = FileManager.default
            try? manager.createDirectory(at: directory, withIntermediateDirectories: true)
            if let size = (try? manager.attributesOfItem(atPath: url.path))?[.size] as? UInt64,
               size > limit {
                let previous = url.appendingPathExtension("1")
                try? manager.removeItem(at: previous)
                try? manager.moveItem(at: url, to: previous)
            }
            if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
            } else {
                try? data.write(to: url)
            }
        }
    }

    /// Waits for the lines queued so far, before a process exits or a share.
    static func flush() {
        queue.sync {}
    }

    static func clear() {
        queue.sync {
            guard let directory else { return }
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private static func timestamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSSZ"
        return formatter.string(from: Date())
    }

    /// This process's memory as the system counts it against its limit.
    static var memory: String {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return "mem ?" }
        return String(format: "mem %.1f MB", Double(info.phys_footprint) / 1_048_576)
    }

    /// Milliseconds since `start`, for the timings in the log.
    static func since(_ start: Date) -> String {
        String(format: "%.0f ms", Date().timeIntervalSince(start) * 1000)
    }
}
