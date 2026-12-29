import Darwin
import Foundation

/// The built-in Codex provider is keyed by "codex" even when renamed in T3.
/// Changing its config folder lets T3 reload the provider without signing out.
struct CodexT3Sync {
    typealias Object = [String: Any]
    let settings: URL

    struct Link: Codable, Equatable {
        let previousHome: String?
    }

    enum Failure: String, LocalizedError {
        case unavailable = "Couldn’t read the local T3 Code settings. Check Settings → Providers."
        case unsupported = "T3 Code needs an enabled Codex provider in existing mode with Account folder left blank."
        case conflict = "The T3 Code config folder changed elsewhere. Check the provider before syncing again."
        case changed = "T3 Code settings changed during the switch. Please retry."
        case write = "Couldn’t update T3 Code. Check the settings file and try again."
        case recovery = "The selection changed during sync. Refresh both apps to check the active account."
        var errorDescription: String? { rawValue }
    }

    static let local = CodexT3Sync(settings: FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".t3/userdata/settings.json"))

    var available: Bool { FileManager.default.fileExists(atPath: settings.path) }

    private struct Snapshot {
        let data: Data
        let info: stat
    }

    private func read() throws -> Snapshot {
        let fd = open(settings.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw Failure.unavailable }
        defer { close(fd) }
        var info = stat()
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              let data = try? file.readToEnd() else { throw Failure.unavailable }
        return Snapshot(data: data, info: info)
    }

    private struct Document {
        var root, instances, main, config: Object
        var home: String? { config["homePath"] as? String }
    }

    private func document(in data: Data) throws -> Document {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? Object,
              let instances = root["providerInstances"] as? Object,
              let main = instances["codex"] as? Object, main["driver"] as? String == "codex",
              main["enabled"] == nil || main["enabled"] as? Bool == true,
              let config = main["config"] as? Object,
              config["setupMode"] == nil || config["setupMode"] as? String == "existing",
              config["shadowHomePath"] == nil || config["shadowHomePath"] as? String == "",
              config["homePath"] == nil || config["homePath"] is String else { throw Failure.unsupported }
        return Document(root: root, instances: instances, main: main, config: config)
    }

    func check(expected: String) throws {
        guard try document(in: read().data).home == expected else { throw Failure.conflict }
    }

    func link(original: URL) throws -> Link {
        let current = try document(in: read().data).home
        if let current, !current.isEmpty {
            let existing = URL(fileURLWithPath: (current as NSString).expandingTildeInPath)
            guard existing.standardizedFileURL.path == original.standardizedFileURL.path else {
                throw Failure.conflict
            }
        }
        return Link(previousHome: current)
    }

    /// Preserve provider ordering, unrelated settings and their exact formatting.
    /// Accept an edit only when the parsed document is the intended one-field change.
    private func edit(_ data: Data, from document: Document, to path: String?) throws -> Data {
        var expected = document
        expected.config["homePath"] = path
        expected.main["config"] = expected.config
        expected.instances["codex"] = expected.main
        expected.root["providerInstances"] = expected.instances

        guard let source = NSString(data: data, encoding: String.Encoding.utf8.rawValue) else {
            throw Failure.unsupported
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        let value = try path.map { String(decoding: try encoder.encode($0), as: UTF8.self) }
        let pattern: String
        if document.home == nil {
            pattern = #""config"\s*:\s*\{(\s*)"#
        } else {
            pattern = #""homePath"\s*:\s*("(?:[^"\\]|\\.)*")"#
        }
        var matches = try NSRegularExpression(pattern: pattern).matches(
            in: source as String, range: NSRange(location: 0, length: source.length))
        // Try the candidate after the provider key first. Nested and unrelated
        // matches must still pass the whole-document equality check below.
        if matches.count > 1 {
            let codex = source.range(of: #""codex"\s*:\s*\{"#, options: .regularExpression)
            if codex.location != NSNotFound,
               let first = matches.firstIndex(where: { $0.range.location >= NSMaxRange(codex) }) {
                matches.swapAt(0, first)
            }
        }
        for match in matches {
            var range = match.range
            var replacement = ""
            if document.home == nil, let value {
                range = NSRange(location: NSMaxRange(range), length: 0)
                replacement = "\"homePath\": \(value)"
                if !document.config.isEmpty { replacement += "," + source.substring(with: match.range(at: 1)) }
            } else if let value {
                range = match.range(at: 1)
                replacement = value
            } else {
                // Remove a following comma, or a preceding one for the last key.
                let after = source.rangeOfCharacter(from: .whitespacesAndNewlines.inverted,
                    range: NSRange(location: NSMaxRange(range), length: source.length - NSMaxRange(range)))
                if after.location != NSNotFound, source.substring(with: after) == "," {
                    let next = source.rangeOfCharacter(from: .whitespacesAndNewlines.inverted,
                        range: NSRange(location: NSMaxRange(after), length: source.length - NSMaxRange(after)))
                    range.length = (next.location == NSNotFound ? NSMaxRange(after) : next.location) - range.location
                } else {
                    let before = source.rangeOfCharacter(from: .whitespacesAndNewlines.inverted,
                        options: .backwards, range: NSRange(location: 0, length: range.location))
                    if before.location != NSNotFound, source.substring(with: before) == "," {
                        range = NSRange(location: before.location, length: NSMaxRange(range) - before.location)
                    }
                }
            }
            let result = Data(source.replacingCharacters(in: range, with: replacement).utf8)
            if let parsed = try? JSONSerialization.jsonObject(with: result) as? NSDictionary,
               parsed.isEqual(to: expected.root) { return result }
        }
        throw Failure.unsupported
    }

    func update(expected: String?, target: String?) throws {
        let old = try read()
        let document = try document(in: old.data)
        guard document.home == expected || document.home == target else { throw Failure.conflict }
        guard document.home != target else { return }
        let new = try edit(old.data, from: document, to: target)
        let fm = FileManager.default
        let temp = settings.deletingLastPathComponent().appendingPathComponent(".gravitybar-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: temp) }
        guard fm.createFile(atPath: temp.path, contents: new, attributes: [.posixPermissions: 0o600]) else {
            throw Failure.write
        }
        try fm.setAttributes([.posixPermissions: Int(old.info.st_mode & 0o777)], ofItemAtPath: temp.path)
        let latest = try read()
        guard latest.info.st_ino == old.info.st_ino, latest.info.st_dev == old.info.st_dev,
              latest.info.st_mode == old.info.st_mode, latest.data == old.data else { throw Failure.changed }
        guard rename(temp.path, settings.path) == 0 else { throw Failure.write }
        let result = try read().data
        if result != new, try self.document(in: result).home != target { throw Failure.changed }
    }
}
