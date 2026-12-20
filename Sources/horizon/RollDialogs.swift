import AppKit
import SwiftUI

struct RollImportOptions {
    let layout: Invert.Layout
    let monochrome: Bool
    let cacheMasters: Bool
    let flatFiles: [URL]
    let metadata: RollMetadata
}

@MainActor
enum RollDialogs {
    static func chooseFolder(for window: NSWindow, prompt: String, message: String,
                             startingAt folder: URL? = nil, canCreate: Bool = false) async -> URL? {
        let chooser = NSOpenPanel()
        chooser.canChooseDirectories = true
        chooser.canChooseFiles = false
        chooser.canCreateDirectories = canCreate
        chooser.prompt = prompt
        chooser.message = message
        if let folder { chooser.directoryURL = folder }
        let response: NSApplication.ModalResponse = await withCheckedContinuation { continuation in
            chooser.beginSheetModal(for: window) { continuation.resume(returning: $0) }
        }
        chooser.orderOut(nil)
        return response == .OK ? chooser.url : nil
    }

    private static func height(_ ideal: CGFloat, in window: NSWindow) -> CGFloat {
        let screen = window.screen ?? NSScreen.main
        return min(ideal, max(360, (screen?.visibleFrame.height ?? 700) - 48))
    }

    static func presentRoll(folder: URL, captures: [URL],
                            layout: Invert.Layout, monochrome: Bool, cacheMasters: Bool,
                            metadata: RollMetadata, settings: Bool, flatFiles: [URL] = [],
                            for parentWindow: NSWindow,
                            save: @escaping (RollMetadata) throws -> Void) async -> RollImportOptions? {
        var initial = metadata
        if initial.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            initial.title = folder.lastPathComponent
        }
        let draft = RollDraft(metadata: initial, captures: captures, settings: settings,
                              threeShot: layout.threeShot, monochrome: monochrome,
                              monoFiles: layout.monoFiles, cacheMasters: cacheMasters, flatFiles: flatFiles)
        let dialogHeight = height(flatFiles.isEmpty ? 638 : 684, in: parentWindow)
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0,
                                                width: 620, height: dialogHeight),
                            styleMask: [.titled], backing: .buffered, defer: false)
        panel.title = settings ? "Roll Settings" : "Import Roll"
        panel.isReleasedWhenClosed = false
        panel.appearance = NSAppearance(named: .aqua)
        panel.backgroundColor = NSColor(FUI.silver)
        let content = NSHostingView(rootView: RollDialogView(
            draft: draft, folder: folder,
            settings: settings, height: dialogHeight,
            cancel: { [weak parentWindow, weak panel] in
                guard let parentWindow, let panel else { return }
                parentWindow.endSheet(panel, returnCode: .cancel)
            },
            accept: { [weak parentWindow, weak panel] in
                guard draft.problem == nil, let parentWindow, let panel else { return }
                do {
                    try save(draft.metadata)
                    parentWindow.endSheet(panel, returnCode: .OK)
                } catch {
                    // Keep all the operator's entries if a drive went offline.
                    draft.saveError = error.localizedDescription
                }
            }))
        panel.contentView = content
        panel.setContentSize(content.fittingSize)
        let response: NSApplication.ModalResponse = await withCheckedContinuation { continuation in
            parentWindow.beginSheet(panel) { code in continuation.resume(returning: code) }
        }
        panel.orderOut(nil)
        panel.contentView = nil
        panel.close()
        guard response == .OK else { return nil }
        let resolved = Invert.layoutAndFilm(threeShot: draft.threeShot, mono: draft.monoFiles)
        return RollImportOptions(layout: resolved.layout,
                                 monochrome: resolved.monochrome ||
                                     (!resolved.settled && draft.monochrome),
                                 cacheMasters: draft.cacheMasters, flatFiles: draft.appliedFlats,
                                 metadata: draft.metadata)
    }

    static func presentMetadata(folder: URL, metadata: RollMetadata,
                                for parentWindow: NSWindow,
                                save: @escaping (RollMetadata) throws -> Void) async {
        let draft = MetadataDraft(metadata: metadata, folder: folder)
        let dialogHeight = height(486, in: parentWindow)
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 620, height: dialogHeight),
                            styleMask: [.titled], backing: .buffered, defer: false)
        panel.title = "Roll Metadata"
        panel.isReleasedWhenClosed = false
        panel.appearance = NSAppearance(named: .aqua)
        panel.backgroundColor = NSColor(FUI.silver)
        panel.contentView = NSHostingView(rootView: RollMetadataDialogView(
            draft: draft, folder: folder, height: dialogHeight,
            cancel: { [weak parentWindow, weak panel] in
                guard let parentWindow, let panel else { return }
                parentWindow.endSheet(panel, returnCode: .cancel)
            },
            accept: { [weak parentWindow, weak panel] in
                guard let parentWindow, let panel else { return }
                do {
                    try save(draft.metadata)
                    parentWindow.endSheet(panel, returnCode: .OK)
                } catch {
                    // Keep the draft editable so the user can fix or retry a failed save.
                    draft.saveError = error.localizedDescription
                }
            }))
        let _: NSApplication.ModalResponse = await withCheckedContinuation { continuation in
            parentWindow.beginSheet(panel) { code in continuation.resume(returning: code) }
        }
        panel.orderOut(nil)
        panel.contentView = nil
        panel.close()
    }

    static func presentExport(metadata: RollMetadata, originalNames: [String],
                              wantTIFF: Bool, wantJPEG: Bool,
                              cropExport: Bool,
                              frameNumbers: [Int]? = nil, captureFolder: URL? = nil,
                              for parentWindow: NSWindow) async -> ExportRequest? {
        guard !originalNames.isEmpty else { return nil }
        guard let parent = await chooseFolder(for: parentWindow, prompt: "Choose Location",
            message: "Choose where to export. You can add a subfolder in the next step.",
            canCreate: true) else { return nil }

        let draft = ExportDraft(metadata: metadata, parent: parent,
                                originalNames: originalNames,
                                wantTIFF: wantTIFF, wantJPEG: wantJPEG,
                                cropExport: cropExport, frameNumbers: frameNumbers,
                                captureFolder: captureFolder)
        return await presentExportOptions(draft, for: parentWindow)
    }

    static func presentExportOptions(_ draft: ExportDraft, for parentWindow: NSWindow) async -> ExportRequest? {
        let dialogHeight = height(526, in: parentWindow)
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 620, height: dialogHeight),
                            styleMask: [.titled], backing: .buffered, defer: false)
        panel.title = "Export Photographs"
        panel.isReleasedWhenClosed = false
        panel.appearance = NSAppearance(named: .aqua)
        panel.backgroundColor = NSColor(FUI.silver)
        let content = NSHostingView(rootView: ExportDialogView(
            draft: draft, height: dialogHeight,
            changeFolder: { [weak panel] in
                guard let panel, panel.attachedSheet == nil else { return }
                Task { @MainActor in
                    let message = draft.folderChoice == .chosen
                        ? "Choose where to export the photographs."
                        : "Choose the location for your export subfolder."
                    let folder = await chooseFolder(for: panel, prompt: "Choose Location",
                        message: message, startingAt: draft.parent, canCreate: true)
                    draft.changeLocation(to: folder)
                }
            },
            cancel: { [weak parentWindow, weak panel] in
                guard let parentWindow, let panel else { return }
                parentWindow.endSheet(panel, returnCode: .cancel)
            },
            accept: { [weak parentWindow, weak panel] in
                guard let parentWindow, let panel, panel.attachedSheet == nil else { return }
                parentWindow.endSheet(panel, returnCode: .OK)
            }))
        panel.contentView = content
        panel.setContentSize(content.fittingSize)
        let response: NSApplication.ModalResponse = await withCheckedContinuation { continuation in
            parentWindow.beginSheet(panel) { code in continuation.resume(returning: code) }
        }
        panel.orderOut(nil)
        panel.contentView = nil
        panel.close()
        guard response == .OK else { return nil }
        return draft.request
    }
}

@MainActor
final class MetadataDraft: ObservableObject {
    @Published var metadata: RollMetadata
    @Published var saveError: String?

    init(metadata: RollMetadata, folder: URL) {
        var initial = metadata
        if initial.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            initial.title = folder.lastPathComponent
        }
        initial.applyFilmDefaults()
        self.metadata = initial
    }
}

@MainActor
struct RollMetadataDialogView: View {
    @ObservedObject var draft: MetadataDraft
    let folder: URL
    let height: CGFloat
    let cancel: () -> Void
    let accept: () -> Void

    var body: some View {
        SheetLayout(title: "Roll Metadata",
                    subtitle: folder.lastPathComponent,
                    note: "Applies to every frame in the roll.", problem: draft.saveError, canRetry: true,
                    action: "Save Metadata", height: height, cancel: cancel, accept: accept) {
            RollMetadataFields(metadata: $draft.metadata)
        }
    }
}

@MainActor
final class RollDraft: ObservableObject {
    @Published var metadata: RollMetadata
    @Published var saveError: String?
    @Published var threeShot: Bool
    @Published var monochrome: Bool
    @Published var cacheMasters: Bool
    @Published var detectFlats = false
    let flatFiles: [URL]
    private let missingFlat: URL?
    var appliedFlats: [URL] { detectFlats ? [] : flatFiles }
    let monoFiles: Bool
    let captureCount: Int
    private let single: Result<Invert.CaptureGroups, Error>
    private let triple: Result<Invert.CaptureGroups, Error>
    let offline: Bool

    var arrangement: Result<Invert.CaptureGroups, Error> { threeShot ? triple : single }
    var problem: String? {
        if offline { return nil }
        if case .failure(let error) = arrangement { return error.localizedDescription }
        if let missingFlat, !detectFlats {
            return "Cannot read \(missingFlat.lastPathComponent). Reconnect and reopen, or choose Detect in roll."
        }
        return nil
    }
    var summary: String {
        if offline { return "Original scans unavailable" }
        let files = captureCount == 1 ? "1 capture file" : "\(captureCount) capture files"
        guard case .success(let groups) = arrangement else { return files }
        let frames = groups.frames.count == 1 ? "1 frame" : "\(groups.frames.count) frames"
        let order = groups.byOrder ? " · R, G, B in filename order" : ""
        return "\(files) → \(frames)\(order)"
    }

    init(metadata: RollMetadata, captures: [URL], settings: Bool, threeShot: Bool, monochrome: Bool,
         monoFiles: Bool, cacheMasters: Bool, flatFiles: [URL] = []) {
        self.flatFiles = flatFiles
        missingFlat = flatFiles.first { !FileManager.default.isReadableFile(atPath: $0.path) }
        var initial = metadata
        initial.applyFilmDefaults()
        captureCount = captures.count
        offline = settings && captures.isEmpty
        single = Result { try Invert.plannedCaptures(captures, layout: monoFiles ? .mono1 : .rgb1) }
        triple = Result { try Invert.plannedCaptures(captures, layout: monoFiles ? .mono3 : .rgb3) }
        self.metadata = initial; self.threeShot = threeShot
        self.monochrome = (monoFiles && !threeShot) || monochrome
        self.monoFiles = monoFiles
        self.cacheMasters = cacheMasters
    }
}

@MainActor
struct RollDialogView: View {
    @ObservedObject var draft: RollDraft
    let folder: URL
    let settings: Bool
    let height: CGFloat
    let cancel: () -> Void
    let accept: () -> Void

    var body: some View {
        SheetLayout(title: settings ? "Roll Settings" : "Import Roll",
                    subtitle: folder.lastPathComponent, summary: draft.summary,
                    note: note, problem: draft.problem ?? draft.saveError, canRetry: draft.problem == nil,
                    action: settings ? "Save Settings" : "Import Roll",
                    height: height, cancel: cancel, accept: accept) {
            VStack(spacing: 16) {
                capturePanel
                RollMetadataFields(metadata: $draft.metadata)
            }
        }
        .onChange(of: draft.threeShot) { _, three in
            if draft.monoFiles && !three { draft.monochrome = true }
        }
    }

    private var note: String {
        if draft.offline { return "Reconnect the scans to change capture or storage settings." }
        if settings { return "Re-invert the roll to apply capture or storage changes." }
        return "Your original scans stay unchanged."
    }

    private var capturePanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            choiceRow("Capture", selection: $draft.threeShot,
                      first: "One capture per frame", second: "Three RGB captures per frame")
                .disabled(draft.captureCount == 0)
            choiceRow("Film", selection: $draft.monochrome,
                      first: "Colour negative", second: "Black & white negative")
                .disabled(draft.monoFiles && !draft.threeShot)
                .help(draft.monoFiles && !draft.threeShot
                      ? "Single channel captures are black and white."
                      : "Choose the photographic film type.")
            choiceRow("Storage", selection: $draft.cacheMasters,
                      first: "Use originals", second: "Cache inverted TIFFs")
                .disabled(draft.captureCount == 0)
            Text(draft.cacheMasters
                 ? "Saves full-size TIFFs for faster reopening and offline editing."
                 : "Skips inverted TIFFs. Keep the originals available for reopening and export.")
                .font(FUI.small()).foregroundStyle(FUI.muted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 84)
            if !draft.flatFiles.isEmpty {
                choiceRow("Flat field", selection: $draft.detectFlats,
                          first: draft.flatFiles.count == 1 ? "Selected reference" : "\(draft.flatFiles.count) selected references",
                          second: "Detect in roll")
                    .help(draft.detectFlats
                          ? "Use local flat, blank or LCC captures if present."
                          : draft.flatFiles.map(\.path).joined(separator: "\n"))
            }
        }
    }

    private func choiceRow(_ title: String, selection: Binding<Bool>,
                           first: String, second: String) -> some View {
        HStack(spacing: 8) {
            Text(title).font(FUI.label(true)).frame(width: 76, alignment: .leading)
            Button(first) { selection.wrappedValue = false }
                .buttonStyle(ConsoleKey(height: 31, lit: !selection.wrappedValue,
                                        font: FUI.label(!selection.wrappedValue)))
            Button(second) { selection.wrappedValue = true }
                .buttonStyle(ConsoleKey(height: 31, lit: selection.wrappedValue,
                                        font: FUI.label(selection.wrappedValue)))
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}
