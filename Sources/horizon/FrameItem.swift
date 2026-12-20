import AppKit
import UniformTypeIdentifiers

/// One frame's edit, preview and optional instrument. Heavy image work uses a
/// snapshot of the print model, so a menu change cannot split a render.
@MainActor
final class FrameItem: Identifiable, ObservableObject {
    let id = UUID()
    let source: FrameSource
    var name: String { source.name }
    var url: URL { source.url }
    nonisolated static let previewEdge = Master.previewEdge

    @Published var edit = Edit() {
        didSet {
            guard edit != oldValue else { return }
            refresh()
            onEdit?()
        }
    }
    @Published private(set) var image: CGImage?
    @Published private(set) var scopes: Scopes?
    @Published private(set) var parade: Parade?
    @Published private(set) var loaded = false
    @Published private(set) var loadError: String?

    var frameRect: Invert.Border?
    var statsGate: Invert.Border?
    var onEdit: (() -> Void)?
    var previewNeutral = false { didSet { if previewNeutral != oldValue { refresh() } } }
    var selected = false {
        didSet { renderOperation?.queuePriority = selected ? .veryHigh : .normal }
    }
    var instrument: RollStore.ScopeMode? {
        didSet { if instrument != oldValue { updateInstrument() } }
    }

    private var prepared: CineonSamples?
    private var master: Master?
    private var loadTask: Task<Master, Error>?
    private var loadGeneration = UUID()
    private var renderOperation: Operation?
    private var renderGeneration = UUID()
    private var instrumentOperation: Operation?
    private var instrumentGeneration = UUID()
    private var renderedMask: Invert.Border?

    // Each render already parallelizes the pixel work. Bound the number of
    // competing frames when changing a print model or pasting across a roll.
    private static let renderQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "Horizon previews"
        queue.maxConcurrentOperationCount = 2
        queue.qualityOfService = .userInitiated
        return queue
    }()

    nonisolated static func stem(of url: URL) -> String {
        let stem = url.deletingPathExtension().lastPathComponent
        if stem.hasSuffix(".ntg") { return String(stem.dropLast(4)) }
        if stem.hasSuffix("_cineon") { return String(stem.dropLast(7)) }
        return stem
    }

    convenience init(url: URL) { self.init(source: FrameSource(master: url)) }

    init(source: FrameSource, prepared: CineonSamples? = nil) {
        self.source = source
        self.prepared = prepared
    }

    func reload() async {
        cancelLoad()
        master = nil
        image = nil
        loaded = false
        loadError = nil
        await loadIfNeeded()
    }

    func cancelLoad() {
        loadGeneration = UUID()
        loadTask?.cancel()
        loadTask = nil
        renderGeneration = UUID()
        renderOperation?.cancel()
        instrumentGeneration = UUID()
        instrumentOperation?.cancel()
    }

    func colourInput() -> RollColourCorrection.Input? {
        master.map { .init(master: $0, edit: edit) }
    }

    func loadIfNeeded() async {
        guard master == nil, !Task.isCancelled else { return }
        let generation = loadGeneration
        if loadTask == nil {
            let frame = statsGate, source = self.source, preview = prepared
            loadTask = Task.detached(priority: .userInitiated) {
                try Task.checkCancellation()
                let result = try preview?.measured(url: source.url, frame: frame)
                    ?? source.load(maxEdge: Master.previewEdge, frame: frame)
                try Task.checkCancellation()
                return result
            }
        }
        guard let task = loadTask else { return }
        do {
            let result = try await task.value
            guard generation == loadGeneration, master == nil, !Task.isCancelled else { return }
            master = result
            prepared = nil
            loaded = true
            loadError = nil
            loadTask = nil
            refresh()
        } catch {
            guard generation == loadGeneration else { return }
            loadTask = nil
            loaded = false
            if !(error is CancellationError) { loadError = error.localizedDescription }
        }
    }

    nonisolated static func turn(_ b: Invert.Border?, by turns: Int) -> Invert.Border? {
        guard var border = b else { return nil }
        for _ in 0..<(((turns % 4) + 4) % 4) {
            border = .init(left: border.bottom, top: border.left, right: border.top, bottom: border.right)
        }
        return border
    }

    /// Coalesce rapid changes. A cancelled operation may already be running,
    /// so check its generation before publishing the result.
    func refresh() {
        guard let master else { return }
        var shown = previewNeutral ? Edit() : edit
        shown.quarterTurns = edit.quarterTurns
        let correction = shown, term = Master.Terminator.current
        renderOperation?.cancel()
        let generation = UUID()
        renderGeneration = generation
        let operation = BlockOperation { [weak self] in
            let result = Result { try master.cgImage(correction, bits: 8, term) }
            Task { @MainActor [weak self] in
                guard let self, self.renderGeneration == generation else { return }
                self.renderOperation = nil
                self.renderedMask = Self.turn(master.frameMask, by: correction.quarterTurns)
                switch result {
                case .success(let image):
                    self.image = image
                    self.loadError = nil
                case .failure(let error):
                    self.image = nil
                    self.loadError = error.localizedDescription
                }
                self.updateInstrument()
            }
        }
        operation.queuePriority = selected ? .veryHigh : .normal
        renderOperation = operation
        Self.renderQueue.addOperation(operation)
    }

    /// Only the selected frame has a visible scope. Switching instruments
    /// reads the displayed image directly and never regrades a photograph.
    private func updateInstrument() {
        instrumentOperation?.cancel()
        let generation = UUID()
        instrumentGeneration = generation
        guard let instrument, let image else {
            scopes = nil
            parade = nil
            return
        }
        let mask = renderedMask
        let operation = BlockOperation { [weak self] in
            let histogram = instrument == .histogram
                ? Scopes.of(image, mask: mask, anchor: Paper.srgbEncode(Paper.printAim)) : nil
            let parade = instrument == .parade ? Parade.of(image, mask: mask) : nil
            Task { @MainActor [weak self] in
                guard let self, self.instrumentGeneration == generation else { return }
                self.scopes = histogram
                self.parade = parade
                self.instrumentOperation = nil
            }
        }
        operation.queuePriority = .high
        instrumentOperation = operation
        Self.renderQueue.addOperation(operation)
    }

    var autoLight: Double { master?.autoLight ?? 0 }
    var levels: (lo: Double, hi: Double)? { master.map { ($0.ends.lo, $0.ends.hi) } }

    nonisolated func export(_ edit: Edit, frame: Invert.Border?, gate: Invert.Border?,
                            to dir: URL, tiff: Bool, jpeg: Bool, cropToFrame: Bool = false,
                            term: Master.Terminator, outputStem: String? = nil,
                            metadata: [String: Any] = [:]) throws {
        try source.export(edit, frame: frame, gate: gate, to: dir, tiff: tiff, jpeg: jpeg,
                          cropToFrame: cropToFrame, term: term, outputStem: outputStem, metadata: metadata)
    }
}
