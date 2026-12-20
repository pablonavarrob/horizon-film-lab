import Foundation

/// Persistent roll files live beside the captures. The TIFF cache is optional.
struct Workspace {
    let captures: URL
    /// `Horizon/`, except where a roll already has the old `Frontier/`
    /// workspace beside it -- that one keeps being used, so renaming the app does
    /// not orphan anyone's edits and cache. New rolls get the new name.
    var root: URL {
        let new = captures.appendingPathComponent("Horizon")
        let old = captures.appendingPathComponent("Frontier")
        let fm = FileManager.default
        if !fm.fileExists(atPath: new.path), fm.fileExists(atPath: old.path) { return old }
        return new
    }
    var edits: URL { root.appendingPathComponent("edits.json") }
    var cache: URL { root.appendingPathComponent("cache") }
    var session: URL { root.appendingPathComponent("session.json") }
    var metadata: URL { root.appendingPathComponent("metadata.json") }
    var borderDebug: URL { root.appendingPathComponent("debug/borders", isDirectory: true) }

    /// Accepts the capture folder, or anything inside its workspace, and works
    /// back to the capture folder either way.
    init(anyOf url: URL) {
        var u = url
        if u.lastPathComponent == "cache" { u = u.deletingLastPathComponent() }
        if u.lastPathComponent == "Horizon" || u.lastPathComponent == "Frontier" {
            u = u.deletingLastPathComponent()
        }
        captures = u
    }

    func makeDirs() throws {
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
    }
}
