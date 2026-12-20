import Foundation
import UniformTypeIdentifiers

/// Freeze the edits, geometry and active print transform at the start of an
/// export. Background work never consults the currently selected frame.
struct RollExport: Sendable {
    struct Job: Sendable {
        let source: FrameSource
        let edit: Edit
        let frame: Invert.Border?
        let gate: Invert.Border?
    }

    let request: ExportRequest
    let workspace: Workspace?
    let jobs: [Job]
    let term: Master.Terminator

    @MainActor
    init(request: ExportRequest, frames: [FrameItem], workspace: Workspace?) {
        self.request = request
        self.workspace = workspace
        jobs = frames.map { Job(source: $0.source, edit: $0.edit, frame: $0.frameRect, gate: $0.statsGate) }
        term = .current
    }

    func run(cancellation: RollCancellation,
             progress: @Sendable (Int) async -> Void) async throws {
        guard !cancellation.isCancelled else { throw CancellationError() }
        if let workspace {
            try CacheManifest.validateExport(captures: workspace.captures, cache: workspace.cache)
        }
        // Check the whole selection before creating the output directory.
        for job in jobs {
            try job.source.validate()
            if cancellation.isCancelled { throw CancellationError() }
        }
        let names = jobs.map { $0.source.name + ".tif" }
        let stems = try request.prepareOutputs(originalNames: names)
        let metadata = request.metadata.imageProperties
        await progress(0)
        for (i, job) in jobs.enumerated() {
            if cancellation.isCancelled { throw CancellationError() }
            try autoreleasepool {
                try job.source.export(job.edit, frame: job.frame, gate: job.gate,
                                      to: request.destination, tiff: request.wantTIFF,
                                      jpeg: request.wantJPEG, cropToFrame: request.cropExport,
                                      term: term, outputStem: stems[i], metadata: metadata)
            }
            await progress(i + 1)
        }
    }
}

extension FrameSource {
    func export(_ edit: Edit, frame: Invert.Border?, gate: Invert.Border?,
                to dir: URL, tiff: Bool, jpeg: Bool, cropToFrame: Bool = false,
                term: Master.Terminator, outputStem: String? = nil,
                metadata: [String: Any] = [:]) throws {
        let full = try load(frame: gate, crop: cropToFrame ? frame : nil)
        let stem = outputStem ?? name
        let rendered = full.render(edit, term)
        if tiff {
            try rendered.write(to: dir.appendingPathComponent(stem + ".tif"),
                               as: .tiff, metadata: metadata)
        }
        if jpeg {
            try rendered.write(to: dir.appendingPathComponent(stem + ".jpg"),
                               as: .jpeg, metadata: metadata)
        }
    }
}
