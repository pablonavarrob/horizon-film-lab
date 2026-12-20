import AppKit
import SwiftUI

@MainActor
final class RollStore: ObservableObject {
    @Published var frames: [FrameItem] = []
    /// Moving the selection while Before is held has to move the neutral view
    /// with it, otherwise the old frame stays stuck uncorrected.
    @Published var selected: Int = 0 {
        didSet {
            guard selected != oldValue else { return }
            if frames.indices.contains(oldValue) {
                frames[oldValue].selected = false
                frames[oldValue].instrument = nil
            }
            updateSelection()
            if showBefore { applyBefore() }
        }
    }
    @Published var workspace: Workspace?
    @Published var status: String = ""
    @Published private var persistenceWarnings: [String: String] = [:]
    var displayedStatus: String {
        let warning = persistenceWarnings.keys.sorted().compactMap { persistenceWarnings[$0] }.joined(separator: " · ")
        if !warning.isEmpty { return warning }
        if requiresReinversion && !isProcessing && !frames.isEmpty {
            return status.isEmpty || status == reinversionMessage
                ? reinversionMessage : status + " · " + reinversionMessage
        }
        return status
    }
    var hasSaveWarning: Bool { !persistenceWarnings.isEmpty }
    @Published var rollMetadata = RollMetadata()
    /// New imports start with carrier handling on. The Settings toggle records
    /// this roll's choice; measurements change after a manual whole-roll rebuild.
    @Published private(set) var carrierMaskEnabled = true
    @Published private(set) var carrierMaskRequiresReinversion = false
    @Published private var incompleteRoll = false
    private var appliedCarrierMaskEnabled = false
    @Published private(set) var cacheMasters = true
    private var appliedCacheMasters = true
    private var hasOriginals = false
    private var preferredCacheMasters: Bool {
        UserDefaults.standard.object(forKey: "cacheMastersOnImport") as? Bool ?? true
    }
    private var appliedLayout: Invert.Layout = .rgb3
    var requiresReinversion: Bool {
        incompleteRoll || carrierMaskRequiresReinversion || flatFieldRequiresReinversion ||
            cacheMasters != appliedCacheMasters || captureMode != appliedLayout
    }
    var reinversionMessage: String {
        if incompleteRoll { return "Incomplete roll — choose Re-invert Whole Roll to recover." }
        let pending: String
        if flatFieldRequiresReinversion { pending = "Flat field change pending" }
        else if carrierMaskRequiresReinversion { pending = "Carrier change pending" }
        else { pending = "Roll settings changed" }
        return pending + " — choose Re-invert Whole Roll to apply."
    }
    var storageLabel: String {
        appliedCacheMasters ? "TIFF cache" : "Originals"
    }

    var canToggleCarrierMask: Bool {
        guard !isProcessing, !isPresentingDialog, !frames.isEmpty,
              let ws = workspace, Invert.loadSession(beside: ws.cache) != nil else { return false }
        return !Self.captures(in: ws.captures).isEmpty
    }

    var automaticCarrierDescription: String {
        guard let ws = workspace, !frames.isEmpty else { return "Open an imported roll to change carrier handling." }
        if isProcessing { return "Finish or cancel processing before changing carrier handling." }
        guard Invert.loadSession(beside: ws.cache) != nil,
              !Self.captures(in: ws.captures).isEmpty else {
            return "The original captures and a saved inversion are needed to change carrier handling."
        }
        if carrierMaskRequiresReinversion {
            return "Selected \(carrierMaskEnabled ? "On" : "Off") · Applied \(appliedCarrierMaskEnabled ? "On" : "Off"). Re-invert Whole Roll to apply."
        }
        return "On by default for new imports. Re-invert Whole Roll applies changes. Generate debug images separately."
    }
    @Published private(set) var exporting = false
    @Published private(set) var lastExportFolder: URL?
    /// Sheets share one guard, including the transitions between folder pickers and options.
    @Published private(set) var isPresentingDialog = false
    @Published private(set) var correctingColour = false
    @Published private(set) var diagnosingBorders = false
    var isProcessing: Bool { inverting || exporting || correctingColour || diagnosingBorders }
    var canExport: Bool {
        !frames.isEmpty && !isProcessing && !isPresentingDialog && !requiresReinversion
    }
    var canReinvertRoll: Bool {
        hasOriginals && workspace != nil && !isProcessing && !isPresentingDialog
    }
    var canReinvertFrame: Bool {
        canReinvertRoll && current != nil && !requiresReinversion
    }
    var canCorrectColour: Bool { canExport && !monochrome }
    var canManageRecents: Bool { !isProcessing && !isPresentingDialog }

    private var dialogParentWindow: NSWindow? {
        guard let app = NSApp, app.modalWindow == nil else { return nil }
        guard let window = app.mainWindow ?? app.keyWindow
            ?? app.windows.first(where: { $0.canBecomeMain && !($0 is NSPanel) }),
              window.sheetParent == nil, window.attachedSheet == nil else { return nil }
        return window
    }

    func cancelProcessing() {
        inversionCancellation?.cancel()
        exportCancellation?.cancel()
        colourCancellation?.cancel()
        diagnosticCancellation?.cancel()
        status = "Cancelling processing…"
    }
    private var rollGeneration = UUID()
    private var editGeneration = UUID()
    private var loadRollTask: Task<Void, Never>?
    private var inversionCancellation: RollCancellation?
    private var exportCancellation: RollCancellation?
    private var colourCancellation: RollCancellation?
    private var diagnosticCancellation: RollCancellation?
    private var restoringRoll = false
    private var batchingEdits = false
    private var unsavedEdits = false
    private var savingEdits: UUID?
    private let editQueue = DispatchQueue(label: "Horizon edit saves", qos: .userInitiated)
    /// Copy / paste corrections between frames.
    @Published var clipboard: Edit?

    enum ScopeMode: String, CaseIterable {
        case histogram, parade
        var label: String { self == .histogram ? "Histogram" : "Parade" }
    }

    @Published var scopeMode: ScopeMode = ScopeMode(
        rawValue: UserDefaults.standard.string(forKey: "scopeMode") ?? "") ?? .histogram {
        didSet {
            UserDefaults.standard.set(scopeMode.rawValue, forKey: "scopeMode")
            updateSelection()
        }
    }
    @Published var showScopes: Bool =
        UserDefaults.standard.object(forKey: "showScopes") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(showScopes, forKey: "showScopes")
            updateSelection()
        }
    }

    private func updateSelection() {
        current?.selected = true
        current?.instrument = showScopes && !focusMode ? scopeMode : nil
    }

    @Published var recents: [RecentRoll] = RollStore.loadRecentOrders()

    /// A batch change such as Paste All is one undo step.
    private typealias EditStep = [(index: Int, edit: Edit)]
    @Published private var undoStack: [EditStep] = []
    @Published private var redoStack: [EditStep] = []
    private static let undoDepth = 200
    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    /// Apply a single operator action, then save the affected roll once.
    func mutate(_ indices: [Int]? = nil, _ change: (inout Edit) -> Void) {
        let idx = (indices ?? [selected]).filter { frames.indices.contains($0) }
        guard !idx.isEmpty else { return }
        let before = idx.map { ($0, frames[$0].edit) }
        batchingEdits = true
        for i in idx {
            var e = frames[i].edit
            change(&e)
            frames[i].edit = e
        }
        batchingEdits = false
        guard before.contains(where: { frames[$0.0].edit != $0.1 }) else { return }
        undoStack.append(before)
        if undoStack.count > Self.undoDepth { undoStack.removeFirst() }
        redoStack.removeAll()
        editsChanged()
    }

    func undo() {
        guard let step = undoStack.popLast() else { status = "Nothing to undo"; return }
        if let inverse = restore(step, action: "Undo") { redoStack.append(inverse) }
    }

    func redo() {
        guard let step = redoStack.popLast() else { status = "Nothing to redo"; return }
        if let inverse = restore(step, action: "Redo") { undoStack.append(inverse) }
    }

    private func restore(_ step: EditStep, action: String) -> EditStep? {
        let valid = step.filter { frames.indices.contains($0.index) }
        guard let first = valid.first else { return nil }
        let inverse = valid.map { ($0.index, frames[$0.index].edit) }
        batchingEdits = true
        for change in valid { frames[change.index].edit = change.edit }
        batchingEdits = false
        selected = first.index
        editsChanged()
        status = valid.count == 1 ? action : "\(action) · \(valid.count) frames"
        return inverse
    }

    /// Compare only the selected frame, preserving its orientation.
    @Published var showBefore = false {
        didSet { applyBefore() }
    }
    /// The selection can move while the Before key is held.
    private weak var beforeFrame: FrameItem?

    private func applyBefore() {
        let want = showBefore ? current : nil
        if let old = beforeFrame, old !== want { old.previewNeutral = false }
        want?.previewNeutral = true
        beforeFrame = want
    }
    /// Keep measurement masks separate from the optional export crop.
    private var geometry = RollGeometry()
    /// Cropping is opt-in because the border detector can miss picture content.
    @Published var cropExport: Bool = UserDefaults.standard.bool(forKey: "cropExport") {
        didSet { UserDefaults.standard.set(cropExport, forKey: "cropExport") }
    }

    /// Remember the formats from the last completed export.
    @Published var wantTIFF: Bool = UserDefaults.standard.object(forKey: "wantTIFF") as? Bool ?? true {
        didSet { UserDefaults.standard.set(wantTIFF, forKey: "wantTIFF") }
    }
    @Published var wantJPEG: Bool = UserDefaults.standard.object(forKey: "wantJPEG") as? Bool ?? true {
        didSet { UserDefaults.standard.set(wantJPEG, forKey: "wantJPEG") }
    }

    @Published private(set) var captureMode: Invert.Layout = .rgb3

    /// Store changes separately so the old frames still describe the applied
    /// recipe after a cancellation or a restart.
    func stageInversion(layout: Invert.Layout, cacheMasters: Bool) {
        guard !isProcessing, workspace != nil else { return }
        guard updateSession({ session in
            session.pendingLayout = layout.rawValue == session.layout ? nil : layout.rawValue
            session.pendingCacheMasters = cacheMasters == session.cacheMasters ? nil : cacheMasters
        }) else { return }
        captureMode = layout
        self.cacheMasters = cacheMasters
    }

    @Published var monochrome: Bool = false {
        didSet {
            Paper.monochrome = monochrome
            guard monochrome != oldValue else { return }
            updateSession { $0.monochrome = monochrome }
            status = monochrome ? "Film: black & white" : "Film: colour negative"
            refreshPrint()
        }
    }

    @Published private(set) var inverting = false

    @discardableResult
    private func updateSession(_ edit: (inout Invert.Session) -> Void) -> Bool {
        guard !restoringRoll, !inverting, let ws = workspace else { return false }
        do {
            var session = try JSONDecoder().decode(Invert.Session.self, from: Data(contentsOf: ws.session))
            edit(&session)
            try RollPersistence.write(session, to: ws.session)
            persistenceWarnings.removeValue(forKey: "session")
            return true
        } catch {
            persistenceWarnings["session"] = "Could not save roll settings: \(error.localizedDescription)"
            return false
        }
    }

    // MARK: - Print and calibration preferences

    @Published private var printSelection = PrintSelection.saved {
        didSet {
            printSelection.save()
            applyPrintModel(printSelection)
        }
    }

    // Both menu paths refer to the same slot. Selecting a file clears the
    // previous transform and refreshes the roll in a single pass.
    var printLUTPath: String {
        get { printSelection.lutPath }
        set { printSelection = newValue.isEmpty ? .paper : .lut(newValue) }
    }

    var iccPath: String {
        get { printSelection.iccPath }
        set { printSelection = newValue.isEmpty ? .paper : .icc(newValue) }
    }

    private var renderGeneration = UUID()

    func refreshPrint() {
        renderGeneration = UUID()
        for frame in frames { frame.refresh() }
    }

    /// Restore the preference values before opening the first frame.
    func restoreGlobals() {
        Paper.monochrome = monochrome
        Paper.newCurve = newCurve
        Paper.kneeHigh = highlightRolloff
        Paper.directSpan = printContrast
        applyPrintModel(printSelection)
    }

    /// Changing a camera reference also changes the default for future imports.
    /// Opening a saved roll only restores its own requested or applied reference.
    @Published private(set) var lccPaths = UserDefaults.standard.stringArray(forKey: "lccPaths") ?? []
    @Published private(set) var flatFieldRequiresReinversion = false

    var canChangeFlatField: Bool {
        !isProcessing && !isPresentingDialog && (workspace == nil || hasOriginals)
    }

    func stageFlatField(_ files: [URL]) {
        guard canChangeFlatField else { return }
        let paths = files.map { $0.deletingLastPathComponent().resolvingSymlinksInPath()
            .appendingPathComponent($0.lastPathComponent).path }.sorted()
        if workspace != nil {
            var pending = false
            guard updateSession({ session in
                pending = paths != session.lcc.sorted()
                session.pendingFlatFields = pending ? paths : nil
            }) else { return }
            flatFieldRequiresReinversion = pending
        }
        lccPaths = paths
        UserDefaults.standard.set(paths, forKey: "lccPaths")
        status = paths.isEmpty ? "Flat field · detect in roll" : "Flat field · \(lccLabel)"
    }

    var current: FrameItem? { frames.indices.contains(selected) ? frames[selected] : nil }

    // MARK: - Opening and saving rolls

    /// Open a prepared roll directly or ask for import settings.
    func accept(_ url: URL) {
        guard !isPresentingDialog else { status = "Close the current dialog first"; return }
        guard !isProcessing else { status = "Finish or cancel the current processing first"; return }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else {
            refreshRecents()
            status = "This folder is unavailable. Reconnect the drive or choose another folder."
            return
        }
        let dir = isDir.boolValue ? url : url.deletingLastPathComponent()
        let ws = Workspace(anyOf: dir)
        let captures = Self.captures(in: ws.captures)
        let session = Invert.loadSession(beside: ws.cache)
        let fromOriginals = session?.sourceRecipe != nil
        if CacheManifest.status(captures: ws.captures, cache: ws.cache, allowOffline: true) == .complete {
            if open(ws) { recordRecent(ws.captures) }
            return
        }
        if fromOriginals && captures.isEmpty {
            status = "This roll uses originals. Reconnect the capture folder to open it."
            return
        }
        let files = (try? FileManager.default.contentsOfDirectory(at: ws.captures, includingPropertiesForKeys: nil)) ?? []
        if files.contains(where: { $0.lastPathComponent.hasSuffix(".ntg.tif") ||
                                   $0.lastPathComponent.hasSuffix("_cineon.tif") ||
                                   $0.lastPathComponent.hasSuffix("_cineon.tiff") }) {
            guard closeRoll() else { return }
            openLoose(ws.captures); recordRecent(ws.captures); return
        }
        guard !captures.isEmpty else {
            status = Self.noCapturesMessage(in: ws.captures)
            return
        }
        newRoll(ws.captures)
    }

    @discardableResult
    func closeRoll() -> Bool {
        guard !isPresentingDialog else { status = "Close the current dialog first"; return false }
        guard flushEdits() else { return false }
        rollGeneration = UUID(); editGeneration = UUID()
        loadRollTask?.cancel(); loadRollTask = nil
        inversionCancellation?.cancel(); exportCancellation?.cancel(); colourCancellation?.cancel()
        diagnosticCancellation?.cancel()
        showBefore = false
        for frame in frames { frame.cancelLoad() }
        undoStack.removeAll(); redoStack.removeAll()
        frames = []; selected = 0; workspace = nil
        lastExportFolder = nil
        focusMode = false
        geometry = RollGeometry()
        persistenceWarnings.removeAll()
        restoringRoll = true
        captureMode = .rgb3; monochrome = false; carrierMaskEnabled = true
        appliedCarrierMaskEnabled = false; carrierMaskRequiresReinversion = false
        incompleteRoll = false
        flatFieldRequiresReinversion = false
        appliedLayout = .rgb3
        appliedCacheMasters = true
        hasOriginals = false
        cacheMasters = true
        rollMetadata = RollMetadata()
        lccPaths = UserDefaults.standard.stringArray(forKey: "lccPaths") ?? []
        restoringRoll = false
        status = inverting ? "Cancelling processing…" : "Roll closed"
        return true
    }

    @discardableResult
    func open(_ ws: Workspace, prepared: [String: PreparedFrame] = [:]) -> Bool {
        let session = Invert.loadSession(beside: ws.cache)
        let sources: [FrameSource]
        do {
            if let session, session.sourceRecipe != nil {
                sources = try FrameSource.originals(in: ws.captures, session: session, prepared: prepared)
            } else {
                sources = FrameSource.cached(in: ws.cache)
            }
        } catch {
            status = error.localizedDescription
            return false
        }
        guard !sources.isEmpty else { status = "No inverted frames found"; return false }
        guard closeRoll() else { return false }
        workspace = ws
        restoringRoll = true
        geometry = RollGeometry(session)
        // Remember how this roll opened without enumerating the capture
        // folder every time SwiftUI draws a button. Recheck before processing.
        hasOriginals = session != nil && !Self.captures(in: ws.captures).isEmpty
        appliedLayout = session.flatMap { Invert.Layout(rawValue: $0.layout) } ?? .rgb3
        captureMode = session?.pendingLayout.flatMap(Invert.Layout.init) ?? appliedLayout
        appliedCacheMasters = session?.cacheMasters ?? true
        cacheMasters = session?.pendingCacheMasters ?? appliedCacheMasters
        monochrome = session?.monochrome ?? false
        appliedCarrierMaskEnabled = session?.carrierMaskEnabled ?? false
        carrierMaskEnabled = session?.pendingCarrierMaskEnabled ?? appliedCarrierMaskEnabled
        carrierMaskRequiresReinversion = session?.pendingCarrierMaskEnabled != nil
        // Opening a roll restores its own reference without overwriting
        // the operator's default for the next import.
        lccPaths = session?.pendingFlatFields ?? session?.lcc ?? []
        flatFieldRequiresReinversion = session?.pendingFlatFields != nil
        loadMetadata(ws)
        restoringRoll = false
        install(sources: sources, prepared: prepared)
        return true
    }

    private func loadMetadata(_ ws: Workspace) {
        do { rollMetadata = try RollPersistence.loadMetadata(from: ws.metadata) }
        catch { persistenceWarnings["metadata"] = "Photographic metadata is unreadable — the file has been preserved" }
        if rollMetadata.title.isEmpty { rollMetadata.title = ws.captures.lastPathComponent }
    }

    func editRollDetails() {
        guard !isPresentingDialog else { return }
        guard !isProcessing, let ws = workspace else {
            status = "Open a roll and finish processing first"
            return
        }
        guard Invert.loadSession(beside: ws.cache) != nil else {
            editRecentMetadata(ws.captures)
            return
        }
        guard let parent = dialogParentWindow else { return }
        let generation = rollGeneration
        isPresentingDialog = true
        Task { @MainActor in
            let choice = await RollDialogs.presentRoll(folder: ws.captures,
                captures: Self.captures(in: ws.captures), layout: captureMode,
                monochrome: monochrome, cacheMasters: cacheMasters,
                metadata: rollMetadata, settings: true, for: parent) { metadata in
                    try self.saveRecentMetadata(metadata, for: ws.captures)
                }
            isPresentingDialog = false
            guard generation == rollGeneration, let choice else { return }
            if captureMode != choice.layout || cacheMasters != choice.cacheMasters {
                stageInversion(layout: choice.layout, cacheMasters: choice.cacheMasters)
            }
            monochrome = choice.monochrome
            status = "Roll details saved"
        }
    }

    func confirmClearRecents() {
        guard canManageRecents, hasRecentHistory, let parent = dialogParentWindow else { return }
        let alert = NSAlert()
        alert.messageText = "Clear recent folders?"
        alert.informativeText = "This clears the list in Horizon, including folders on disconnected drives. Your scans, edits and metadata stay where they are."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Clear List").hasDestructiveAction = true
        isPresentingDialog = true
        alert.beginSheetModal(for: parent) { [weak self] response in
            guard let self else { return }
            if response == .alertSecondButtonReturn { self.clearRecents() }
            self.isPresentingDialog = false
        }
    }

    /// Edit a recent order without opening its images or changing the active roll.
    func editRecentMetadata(_ folder: URL) {
        guard canManageRecents, let parent = dialogParentWindow else { return }
        let target = Workspace(anyOf: folder)
        let metadata: RollMetadata
        do { metadata = try RollPersistence.loadMetadata(from: target.metadata) }
        catch {
            let alert = NSAlert()
            alert.messageText = "Roll metadata could not be opened"
            alert.informativeText = error.localizedDescription
            alert.addButton(withTitle: "OK")
            isPresentingDialog = true
            alert.beginSheetModal(for: parent) { [weak self] _ in
                self?.isPresentingDialog = false
            }
            return
        }
        isPresentingDialog = true
        Task { @MainActor in
            defer { isPresentingDialog = false }
            await RollDialogs.presentMetadata(folder: target.captures, metadata: metadata,
                                               for: parent) { updated in
                try self.saveRecentMetadata(updated, for: target.captures)
            }
        }
    }

    /// Persist photographic details only. Cache, inversion settings and edits
    /// are deliberately outside this operation, including for legacy workspaces.
    func saveRecentMetadata(_ metadata: RollMetadata, for folder: URL) throws {
        let target = Workspace(anyOf: folder)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: target.captures.path, isDirectory: &isDirectory),
              isDirectory.boolValue else { throw Err("This roll folder is no longer available.") }
        try RollPersistence.saveMetadata(metadata, to: target.metadata)
        if workspace?.captures.standardizedFileURL.resolvingSymlinksInPath().path
            == target.captures.standardizedFileURL.resolvingSymlinksInPath().path {
            rollMetadata = metadata
            persistenceWarnings.removeValue(forKey: "metadata")
        }
        refreshRecents()
        status = "Roll metadata saved"
    }

    /// Skip an unnecessary rewrite when closing. A damaged edits file must
    /// not trap a user who opened the roll without changing anything.
    func flushEdits() -> Bool { !unsavedEdits || saveEdits() }

    private func loadEdits() {
        guard let ws = workspace, FileManager.default.fileExists(atPath: ws.edits.path) else { return }
        do {
            let map = try JSONDecoder().decode([String: Edit].self, from: Data(contentsOf: ws.edits))
            batchingEdits = true
            for frame in frames { if let edit = map[frame.name] { frame.edit = edit } }
            batchingEdits = false
            persistenceWarnings.removeValue(forKey: "edits")
        } catch { persistenceWarnings["edits"] = "edits.json is unreadable — preserved for recovery" }
    }

    private func editsChanged() {
        editGeneration = UUID()
        guard workspace != nil, !restoringRoll, !batchingEdits else { return }
        unsavedEdits = true
        enqueueEdits()
    }

    /// Save immediately without blocking keyboard input on a slow drive.
    /// While one save runs, keep editing in memory. Its completion picks up
    /// the latest state, so an entire burst needs at most one queued follow-up.
    private func enqueueEdits() {
        guard savingEdits == nil, let ws = workspace else { return }
        let revision = editGeneration
        let snapshot = EditSnapshot(workspace: ws, frames: frames)
        savingEdits = revision
        editQueue.async { [weak self] in
            let result = Result { try snapshot.save() }
            Task { @MainActor [weak self] in
                guard let self, self.savingEdits == revision else { return }
                self.savingEdits = nil
                if self.editGeneration == revision {
                    self.recordSave(result)
                } else {
                    self.enqueueEdits()
                }
            }
        }
    }

    /// Closing, switching rolls, re-inverting and quitting must wait for
    /// the latest edits. Ignore any prior completion still on the main queue.
    @discardableResult
    func saveEdits() -> Bool {
        guard !batchingEdits, !restoringRoll, let ws = workspace else { return true }
        savingEdits = nil
        let snapshot = EditSnapshot(workspace: ws, frames: frames)
        recordSave(editQueue.sync { Result { try snapshot.save() } })
        return !unsavedEdits
    }

    private func recordSave(_ result: Result<Void, Error>) {
        switch result {
        case .success:
            unsavedEdits = false
            persistenceWarnings.removeValue(forKey: "edits")
        case .failure(let error):
            unsavedEdits = true
            persistenceWarnings["edits"] = "Could not save edits — existing file preserved. \(error.localizedDescription)"
        }
    }

    func openLoose(_ dir: URL) {
        let sources = FrameSource.cached(in: dir)
        guard !sources.isEmpty else { status = "No inverted frames in \(dir.lastPathComponent)"; return }
        let ws = Workspace(anyOf: dir)
        workspace = ws
        hasOriginals = false
        loadMetadata(ws)
        install(sources: sources)
    }

    private func makeFrame(source: FrameSource, preview: CineonSamples?, edit: Edit = Edit()) -> FrameItem {
        let item = FrameItem(source: source, prepared: preview)
        item.edit = edit
        item.frameRect = geometry.frames[item.name]
        item.statsGate = geometry.statisticsGate(for: item.name)
        item.onEdit = { [weak self] in
            guard let self, !self.batchingEdits else { return }
            self.editsChanged()
        }
        return item
    }

    private func install(sources: [FrameSource], prepared: [String: PreparedFrame] = [:]) {
        frames = sources.map { makeFrame(source: $0, preview: prepared[$0.name]?.preview) }
        selected = 0
        updateSelection()
        status = frames.count == 1 ? "Loading preview…" : "Loading \(frames.count) previews…"
        loadEdits()
        loadRollTask = Task { await loadAll() }
    }

    private func loadAll(reportProgress: Bool = true) async {
        let generation = rollGeneration
        var pending = frames.filter { !$0.loaded }
        let total = frames.count
        var loaded = total - pending.count
        let workers = appliedCacheMasters ? 3 : 2
        await withTaskGroup(of: Void.self) { group in
            var active = 0
            while !pending.isEmpty || active > 0 {
                guard !Task.isCancelled, generation == rollGeneration else { group.cancelAll(); return }
                while !pending.isEmpty && active < workers {
                    // Revisit the selection after every load. Navigation can
                    // change while the first batch is still decoding.
                    let index = pending.firstIndex { $0 === current } ?? 0
                    let frame = pending.remove(at: index)
                    group.addTask { await frame.loadIfNeeded() }
                    active += 1
                }
                await group.next()
                active -= 1
                loaded += 1
                if reportProgress, !isProcessing, generation == rollGeneration, !Task.isCancelled {
                    status = "Loading previews \(loaded)/\(total)…"
                }
            }
        }
        guard reportProgress, !Task.isCancelled, generation == rollGeneration, !isProcessing else { return }
        let failed = frames.filter { !$0.loaded }.count
        if failed == 0 {
            status = total == 1 ? "1 frame ready" : "\(total) frames ready"
        } else {
            let problem = failed == 1 ? "1 preview failed." : "\(failed) previews failed."
            status = "\(problem) Select the frame and choose Retry."
        }
    }

    /// Only external transforms use this highlight shoulder.
    @Published var highlightRolloff: Double = {
        let v = UserDefaults.standard.double(forKey: "highlightRolloff")
        return Paper.rolloffChoices.contains { $0.value == v } ? v : 0.30
    }() {
        didSet {
            UserDefaults.standard.set(highlightRolloff, forKey: "highlightRolloff")
            Paper.kneeHigh = highlightRolloff
            refreshPrint()
        }
    }

    /// The built-in curve's span. Built-in terminator only.
    @Published var printContrast: Double = {
        let v = UserDefaults.standard.double(forKey: "printContrast")
        return Paper.contrastChoices.contains { $0.value == v } ? v : 1.4
    }() {
        didSet {
            UserDefaults.standard.set(printContrast, forKey: "printContrast")
            Paper.directSpan = printContrast
            refreshPrint()
        }
    }

    @Published var newCurve: Bool =
        (UserDefaults.standard.object(forKey: "newCurve") as? Bool) ?? true {
        didSet {
            UserDefaults.standard.set(newCurve, forKey: "newCurve")
            Paper.newCurve = newCurve
            // Redraw with the chosen curve; toneSlopes limits the legacy range
            // without rewriting the frame's saved contrast adjustment.
            refreshPrint()
            status = newCurve ? "Shouldered contrast curve" : "Legacy contrast curve"
        }
    }
    // MARK: - Roll correction and diagnostics

    func correctRollColour() {
        guard !requiresReinversion else { status = reinversionMessage; return }
        guard !isProcessing, !frames.isEmpty else { status = "Open a roll and finish processing first"; return }
        guard !monochrome else { status = "Colour correction is unavailable for black-and-white film"; return }
        let generation = rollGeneration, edits = editGeneration, cancellation = RollCancellation()
        colourCancellation = cancellation; correctingColour = true
        let items = frames
        status = "Preparing roll colour samples…"
        Task {
            for frame in items {
                if cancellation.isCancelled { break }
                await frame.loadIfNeeded()
            }
            guard !cancellation.isCancelled, generation == rollGeneration else {
                if colourCancellation === cancellation { correctingColour = false }; return
            }
            guard edits == editGeneration, items.allSatisfy({ $0.loaded }) else {
                correctingColour = false; status = "Finish loading and editing, then run colour correction again"; return
            }
            let input = items.compactMap { $0.colourInput() }, term = Master.Terminator.current
            let signature = renderGeneration
            status = "Correcting roll colour…"
            let result = await Task.detached(priority: .userInitiated) {
                RollColourCorrection.estimate(input, term: term, cancelled: { cancellation.isCancelled })
            }.value
            guard colourCancellation === cancellation else { return }
            correctingColour = false
            guard !cancellation.isCancelled, generation == rollGeneration,
                  edits == editGeneration, signature == renderGeneration else {
                if generation == rollGeneration { status = "The roll changed; run colour correction again" }; return
            }
            guard let result else { status = "Not enough consistent neutral evidence — colour unchanged"; return }
            mutate(Array(frames.indices)) {
                $0.autoCyan = result.cyan; $0.autoMagenta = result.magenta; $0.autoYellow = result.yellow
            }
            status = String(format: "Roll colour C%+.1f M%+.1f Y%+.1f — %d frames, %.0f%% evidence · Undo to revert",
                            result.cyan, result.magenta, result.yellow, result.frames, result.fraction * 100)
        }
    }

    func toggleCarrierMask() {
        guard canToggleCarrierMask, let ws = workspace else {
            status = automaticCarrierDescription; return
        }
        do {
            var session = try JSONDecoder().decode(Invert.Session.self,
                                                    from: Data(contentsOf: ws.session))
            let requested = !carrierMaskEnabled
            let needsRebuild = requested != session.carrierMaskEnabled
                || CacheManifest.status(captures: ws.captures, cache: ws.cache) != .complete
            session.pendingCarrierMaskEnabled = needsRebuild ? requested : nil
            try RollPersistence.write(session, to: ws.session)
            carrierMaskEnabled = requested
            carrierMaskRequiresReinversion = needsRebuild
            persistenceWarnings.removeValue(forKey: "session")
            status = needsRebuild ? reinversionMessage : "Pending carrier change cleared"
        } catch {
            persistenceWarnings["session"] = "Could not save carrier setting: \(error.localizedDescription)"
        }
    }

    var hasBorderDebugImages: Bool {
        guard let folder = workspace?.borderDebug,
              let reports = try? FileManager.default.contentsOfDirectory(at: folder,
                  includingPropertiesForKeys: nil, options: .skipsHiddenFiles) else { return false }
        return reports.contains { $0.lastPathComponent.hasPrefix("border-debug-") }
    }

    func showBorderDebugImages() {
        guard let folder = workspace?.borderDebug, hasBorderDebugImages else {
            status = "Choose Settings → Generate Border Debug Images first"; return
        }
        NSWorkspace.shared.open(folder)
    }

    /// Rerun detection for inspection without changing the applied measurements.
    func generateBorderDebugImages() {
        guard canReinvertRoll, let ws = workspace else {
            status = "Open a roll with its original captures and finish processing first"
            return
        }
        let generation = rollGeneration, layout = appliedLayout, cancellation = RollCancellation()
        diagnosticCancellation = cancellation; diagnosingBorders = true
        status = "Analyzing borders and repeated carrier geometry…"
        Task.detached(priority: .userInitiated) {
            do {
                let report = try Invert.writeBorderDiagnostics(dir: ws.captures, layout: layout,
                    out: ws.cache, destination: ws.borderDebug,
                    cancellation: { cancellation.isCancelled },
                    progress: { message in
                        Task { @MainActor in
                            if generation == self.rollGeneration,
                               self.diagnosticCancellation === cancellation,
                               !cancellation.isCancelled { self.status = message }
                        }
                    })
                await MainActor.run {
                    guard self.diagnosticCancellation === cancellation else { return }
                    self.diagnosingBorders = false; self.diagnosticCancellation = nil
                    guard generation == self.rollGeneration, !cancellation.isCancelled else { return }
                    self.status = report.summary
                    if !NSWorkspace.shared.open(report.preview) {
                        NSWorkspace.shared.activateFileViewerSelecting([report.preview])
                    }
                }
            } catch {
                await MainActor.run {
                    guard self.diagnosticCancellation === cancellation else { return }
                    self.diagnosingBorders = false; self.diagnosticCancellation = nil
                    guard generation == self.rollGeneration else { return }
                    self.status = cancellation.isCancelled ? "Border analysis cancelled"
                        : "Border analysis stopped: \(error.localizedDescription)"
                }
            }
        }
    }

    // MARK: - Viewing and review

    @Published var focusMode = false {
        didSet { updateSelection() }
    }

    func toggleFocus() {
        guard current != nil, !isPresentingDialog else { return }
        focusMode.toggle()
    }

    @Published var reviewGrid = false
    /// 6, 8 or 12. Persisted because it is a preference about your screen.
    @Published var gridSize: Int = {
        let v = UserDefaults.standard.integer(forKey: "gridSize")
        return [6, 8, 12].contains(v) ? v : 6
    }() {
        didSet { UserDefaults.standard.set(gridSize, forKey: "gridSize") }
    }

    // MARK: - Export

    func showLastExport() {
        guard let folder = lastExportFolder else { return }
        if !NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: folder.path) {
            status = "The export folder is no longer available."
        }
    }

    func exportAll(selectedOnly: Bool = false) {
        guard !isPresentingDialog else { return }
        guard !requiresReinversion else { status = reinversionMessage; return }
        guard !isProcessing else { status = "Finish current processing first"; return }
        let chosen = selectedOnly ? (current.map { [$0] } ?? []) : frames
        guard !chosen.isEmpty else { status = "Nothing to export"; return }
        guard let parent = dialogParentWindow else {
            status = "Close the current dialog before exporting"
            return
        }
        let names = chosen.map { $0.name + ".tif" }
        let generation = rollGeneration, metadata = rollMetadata
        let numbers = selectedOnly ? [selected + 1] : nil
        isPresentingDialog = true
        // Leave the SwiftUI button action before displaying either sheet. A
        // nested runModal here blocks the UI updates made by export controls.
        Task { @MainActor in
            let request = await RollDialogs.presentExport(metadata: metadata, originalNames: names,
                wantTIFF: wantTIFF, wantJPEG: wantJPEG, cropExport: cropExport,
                frameNumbers: numbers, captureFolder: workspace?.captures, for: parent)
            isPresentingDialog = false
            guard generation == rollGeneration, let request else { return }
            guard !isProcessing, !requiresReinversion else {
                status = "The roll changed while choosing export options; open Export again"; return
            }
            startExport(request, frames: chosen)
        }
    }

    private func startExport(_ request: ExportRequest, frames chosen: [FrameItem]) {
        let batch = RollExport(request: request, frames: chosen, workspace: workspace)
        let generation = rollGeneration
        let cancellation = RollCancellation()
        exportCancellation = cancellation
        lastExportFolder = nil
        exporting = true
        let count = chosen.count == 1 ? "1 frame" : "\(chosen.count) frames"
        status = "Checking \(count)…"

        Task {
            defer {
                exporting = false
                exportCancellation = nil
            }
            do {
                try await Task.detached(priority: .userInitiated) {
                    try await batch.run(cancellation: cancellation) { count in
                        await MainActor.run {
                            if generation == self.rollGeneration, !cancellation.isCancelled {
                                self.status = "Exporting \(count)/\(chosen.count)…"
                            }
                        }
                    }
                }.value
                guard generation == rollGeneration else { return }
                wantTIFF = request.wantTIFF
                wantJPEG = request.wantJPEG
                cropExport = request.cropExport
                lastExportFolder = request.destination
                status = "Exported \(count) to \(request.destination.lastPathComponent)"
            } catch {
                guard generation == rollGeneration else { return }
                status = cancellation.isCancelled
                    ? "Export cancelled. Completed files are still in the export folder."
                    : "Export stopped. \(error.localizedDescription)"
            }
        }
    }

    // MARK: - Import and re-inversion

    func newRoll(_ folder: URL? = nil) {
        guard !isPresentingDialog else { status = "Close the current dialog first"; return }
        guard !isProcessing else { status = "Finish current processing first"; return }
        guard let parent = dialogParentWindow else { return }
        let generation = rollGeneration
        isPresentingDialog = true
        Task { @MainActor in
            defer { isPresentingDialog = false }
            let dir: URL
            if let folder {
                dir = folder
            } else {
                guard let url = await RollDialogs.chooseFolder(for: parent, prompt: "Choose Scans",
                    message: "Choose the folder containing one roll of TIFF, PNG or RAW scans.") else { return }
                dir = url
            }
            let ws = Workspace(anyOf: dir)
            let urls = Self.captures(in: ws.captures)
            guard !urls.isEmpty else {
                status = Self.noCapturesMessage(in: ws.captures)
                return
            }
            let saved = Invert.loadSession(beside: ws.cache)
            let savedLayout = saved.flatMap { Invert.Layout(rawValue: $0.pendingLayout ?? $0.layout) }
            let suggestion = savedLayout == nil ? Invert.suggestLayout(urls) : nil
            let metadata: RollMetadata
            do { metadata = try RollPersistence.loadMetadata(from: ws.metadata) }
            catch { status = "Roll metadata cannot be read; metadata.json has been preserved"; return }
            let references = saved?.pendingFlatFields ?? saved?.lcc
                ?? UserDefaults.standard.stringArray(forKey: "lccPaths") ?? []
            let choice = await RollDialogs.presentRoll(folder: ws.captures, captures: urls,
                layout: savedLayout ?? suggestion?.layout ?? .rgb1,
                monochrome: saved?.monochrome ?? suggestion?.monochrome ?? false,
                cacheMasters: saved?.pendingCacheMasters ?? saved?.cacheMasters ?? preferredCacheMasters,
                metadata: metadata, settings: false,
                flatFiles: references.map { URL(fileURLWithPath: $0) }, for: parent) { updated in
                    guard self.flushEdits() else { throw Err(self.displayedStatus) }
                    try Self.saveImportMetadata(updated, in: ws, expecting: urls)
                }
            guard let choice, generation == rollGeneration else { return }
            // End the dialog guard before intentionally replacing the active roll.
            isPresentingDialog = false
            guard closeRoll() else { return }
            if saved == nil {
                UserDefaults.standard.set(choice.cacheMasters, forKey: "cacheMastersOnImport")
            }
            restoringRoll = true
            captureMode = choice.layout
            cacheMasters = choice.cacheMasters
            monochrome = choice.monochrome
            rollMetadata = choice.metadata
            restoringRoll = false
            startInversion(ws, layout: choice.layout, monochrome: choice.monochrome,
                           carrier: saved?.pendingCarrierMaskEnabled ?? saved?.carrierMaskEnabled ?? true,
                           lcc: choice.flatFiles, only: nil)
        }
    }

    /// Recheck the displayed set before creating a workspace or replacing an open roll.
    static func saveImportMetadata(_ metadata: RollMetadata, in workspace: Workspace,
                                   expecting captures: [URL]) throws {
        let current = Self.captures(in: workspace.captures)
        guard !current.isEmpty else {
            throw Err("The scans are unavailable. Reconnect the folder and try again.")
        }
        guard Set(current) == Set(captures) else {
            throw Err("The scans in this folder changed. Reopen Import Roll to review the new frame count.")
        }
        try RollPersistence.saveMetadata(metadata, to: workspace.metadata)
    }

    func reinvert(selectedOnly: Bool) {
        guard !isProcessing, !isPresentingDialog, let ws = workspace else {
            status = "Open a roll and finish processing first"
            return
        }
        guard hasOriginals, !Self.captures(in: ws.captures).isEmpty else {
            status = "Reconnect the original captures and reopen this roll to re-invert it."
            return
        }
        guard !selectedOnly || !requiresReinversion else {
            status = reinversionMessage; return
        }
        let only: Set<String>? = selectedOnly ? current.map { Set([$0.name]) } : nil
        if selectedOnly && only == nil { return }
        guard flushEdits() else { return }
        // A selected-frame rebuild keeps the existing roll's measurement recipe.
        // A manually requested whole-roll rebuild applies this roll's choice.
        startInversion(ws, layout: captureMode, monochrome: monochrome,
                       carrier: selectedOnly ? appliedCarrierMaskEnabled : carrierMaskEnabled,
                       lcc: lccURLs, only: only, forceRebuild: !selectedOnly)
    }

    private func startInversion(_ ws: Workspace, layout: Invert.Layout, monochrome: Bool,
                                carrier: Bool, lcc: [URL], only: Set<String>?, forceRebuild: Bool = false) {
        let generation = rollGeneration, cancellation = RollCancellation(), keepSelection = selected
        let saved = Invert.loadSession(beside: ws.cache)
        let importing = workspace == nil
        let cache = cacheMasters
        let flats = only == nil ? lcc : (saved?.lcc.map { URL(fileURLWithPath: $0) } ?? lcc)
        inversionCancellation = cancellation; inverting = true
        loadRollTask?.cancel()
        // The old previews remain usable if an inversion is cancelled.
        // Only a pending decode needs to stop while the files are changing.
        for frame in frames where !frame.loaded { frame.cancelLoad() }
        status = "Processing captures…"
        Task.detached(priority: .userInitiated) {
            do {
                let prepared = try Invert.run(dir: ws.captures, layout: layout,
                    perFrameBase: saved?.perFrameBase ?? true, out: ws.cache, only: only,
                    forceRebuild: forceRebuild, useBorder: saved?.useBorder ?? true,
                    lcc: flats, monochrome: monochrome, carrierMaskEnabled: carrier,
                    cacheMasters: cache, preparePreviews: true,
                    cancellation: { cancellation.isCancelled },
                    progress: { message in
                        Task { @MainActor in
                            if generation == self.rollGeneration, self.inverting,
                               self.inversionCancellation === cancellation, !cancellation.isCancelled {
                                self.status = message
                            }
                        }
                    })
                await MainActor.run {
                    self.inverting = false
                    self.inversionCancellation = nil
                    guard generation == self.rollGeneration else { return }
                    if let only, self.replaceRebuiltFrame(only, in: ws, prepared: prepared) { return }
                    guard self.open(ws, prepared: prepared) else { return }
                    self.selected = min(keepSelection, max(self.frames.count - 1, 0))
                    // A rebuild shouldn't put a cleared roll back into Open Recent.
                    if importing { self.recordRecent(ws.captures) }
                }
            } catch {
                await MainActor.run {
                    self.inverting = false
                    self.inversionCancellation = nil
                    if generation == self.rollGeneration {
                        let session = Invert.loadSession(beside: ws.cache)
                        if let pending = session?.pendingCarrierMaskEnabled {
                            self.carrierMaskEnabled = pending
                        }
                        self.carrierMaskRequiresReinversion = session?.pendingCarrierMaskEnabled != nil
                        self.incompleteRoll = !self.frames.isEmpty &&
                            CacheManifest.status(captures: ws.captures, cache: ws.cache) != .complete
                        self.status = cancellation.isCancelled ? "Processing cancelled" : "Processing stopped: \(error.localizedDescription)"
                        if self.frames.contains(where: { !$0.loaded }) {
                            self.loadRollTask = Task { await self.loadAll(reportProgress: false) }
                        }
                    }
                }
            }
        }
    }

    /// A single rebuild normally leaves the other measurements intact. Keep
    /// their already decoded images, selection and undo history. If a changed
    /// source or calibration caused a wider rebuild, reopen the committed roll.
    private func replaceRebuiltFrame(_ requested: Set<String>, in ws: Workspace,
                                     prepared: [String: PreparedFrame]) -> Bool {
        guard requested.count == 1, let name = requested.first,
              prepared.count == 1, let result = prepared[name],
              let index = frames.firstIndex(where: { $0.name == name }),
              let session = Invert.loadSession(beside: ws.cache),
              session.layout == appliedLayout.rawValue, session.cacheMasters == appliedCacheMasters,
              session.monochrome == monochrome, !session.hasPendingChanges else { return false }
        let next = RollGeometry(session)
        for item in frames where item.name != name {
            guard item.frameRect == next.frames[item.name],
                  item.statsGate == next.statisticsGate(for: item.name) else { return false }
        }

        let previous = frames[index]
        let source: FrameSource
        if session.cacheMasters {
            source = previous.source
        } else {
            // Respect the original RAM allowance even after visiting every frame.
            let fits = (result.full?.rgb.count ?? 0) <= previous.source.retainedSampleCount
            guard let sources = try? FrameSource.originals(in: ws.captures, session: session,
                                                            prepared: fits ? prepared : [:]),
                  sources.map(\.name) == frames.map(\.name) else { return false }
            source = sources[index]
        }
        geometry = next
        let replacement = makeFrame(source: source, preview: result.preview, edit: previous.edit)
        frames[index] = replacement
        updateSelection()
        if showBefore { applyBefore() }
        previous.onEdit = nil
        previous.cancelLoad()
        status = "Re-inverted \(name)"
        loadRollTask = Task { await loadAll(reportProgress: false) }
        return true
    }

    func openPanel() {
        guard !isPresentingDialog else { status = "Close the current dialog first"; return }
        guard !isProcessing else { status = "Finish current processing first"; return }
        guard let parent = dialogParentWindow else { return }
        isPresentingDialog = true
        Task { @MainActor in
            let url = await RollDialogs.chooseFolder(for: parent, prompt: "Open Roll",
                message: "Choose a saved roll folder. New scans will open in Import Roll.")
            isPresentingDialog = false
            if let url { accept(url) }
        }
    }

}

extension RollStore {
    private static func noCapturesMessage(in folder: URL) -> String {
        "No scans found in \(folder.lastPathComponent). Choose a folder with TIFF, PNG or supported RAW files."
    }

    nonisolated static func captures(in dir: URL) -> [URL] {
        ((try? CaptureDecoder.files(in: dir)) ?? []).filter { !Invert.isLCC($0) }
    }
}
