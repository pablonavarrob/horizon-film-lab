import SwiftUI

@MainActor
final class ExportDraft: ObservableObject {
    enum FolderChoice { case chosen, rollTitle, custom }
    @Published var folderChoice: FolderChoice = .rollTitle
    @Published var customFolder = ""
    @Published var filenamePattern = ExportNaming.defaultPattern
    @Published var wantTIFF: Bool
    @Published var wantJPEG: Bool
    @Published var cropExport: Bool
    @Published private(set) var parent: URL
    let metadata: RollMetadata
    let originalNames: [String]
    let frameNumbers: [Int]?
    let captureFolder: URL?

    init(metadata: RollMetadata, parent: URL, originalNames: [String],
         wantTIFF: Bool, wantJPEG: Bool, cropExport: Bool,
         frameNumbers: [Int]?, captureFolder: URL? = nil) {
        self.captureFolder = captureFolder
        self.metadata = metadata; self.parent = parent; self.originalNames = originalNames
        self.frameNumbers = frameNumbers
        self.wantTIFF = wantTIFF; self.wantJPEG = wantJPEG; self.cropExport = cropExport
        if metadata.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            folderChoice = .chosen
        }
    }

    func changeLocation(to folder: URL?) {
        if let folder { parent = folder }
    }

    var request: ExportRequest {
        let folder: String?
        switch folderChoice {
        case .rollTitle:
            folder = (try? ExportNaming.safeComponent(metadata.title,
                                                      label: "export folder name"))
                ?? metadata.title.trimmingCharacters(in: .whitespacesAndNewlines)
        case .custom: folder = customFolder.trimmingCharacters(in: .whitespacesAndNewlines)
        case .chosen: folder = nil
        }
        return ExportRequest(parentDestination: parent, subfolderName: folder,
                             filenamePattern: filenamePattern, wantTIFF: wantTIFF,
                             wantJPEG: wantJPEG, cropExport: cropExport, metadata: metadata,
                             frameNumbers: frameNumbers, captureFolder: captureFolder)
    }

    /// The checker takes a snapshot so no background work reads a live text field.
    struct Check: Equatable, Sendable {
        let request: ExportRequest
        let names: [String]

        var problem: String? {
            do {
                try request.validateOutputs(originalNames: names)
                return nil
            } catch {
                return error.localizedDescription
            }
        }
    }

    var check: Check { Check(request: request, names: originalNames) }

    var selection: String {
        if originalNames.count == 1, let number = frameNumbers?.first { return "Frame \(number)" }
        return originalNames.count == 1 ? "1 frame" : "\(originalNames.count) frames"
    }

    var summary: String {
        let files = originalNames.count * ((wantTIFF ? 1 : 0) + (wantJPEG ? 1 : 0))
        let count = files == 1 ? "1 file" : "\(files) files"
        let frame = cropExport ? "Crop when a border is detected" : "Full frame"
        return [count, "sRGB", frame].joined(separator: "  ·  ")
    }

    var example: String {
        guard wantTIFF || wantJPEG, let name = originalNames.first,
              frameNumbers == nil || frameNumbers?.count == originalNames.count,
              let stem = try? ExportNaming.stem(pattern: filenamePattern,
                                                metadata: metadata,
                                                frame: request.frameNumber(at: 0),
                                                originalName: name) else { return "—" }
        return [wantTIFF ? stem + ".tif" : nil, wantJPEG ? stem + ".jpg" : nil]
            .compactMap { $0 }.joined(separator: "  ·  ")
    }
}

@MainActor
struct ExportDialogView: View {
    @ObservedObject var draft: ExportDraft
    @StateObject private var patternEditor = ExportPatternEditor()
    @State private var result: (check: ExportDraft.Check, problem: String?)?
    let height: CGFloat
    let changeFolder: () -> Void
    let cancel: () -> Void
    let accept: () -> Void

    var body: some View {
        let check = draft.check
        let checking = result?.check != check
        SheetLayout(title: "Export Photographs",
                    subtitle: draft.metadata.title.isEmpty ? "Horizon" : draft.metadata.title,
                    summary: draft.selection, note: draft.summary,
                    problem: checking ? nil : result?.problem, checking: checking,
                    action: "Export", height: height, cancel: cancel, accept: accept) {
            VStack(alignment: .leading, spacing: 16) {
                folder
                FUI.rule.frame(height: 1)
                filenames
                FUI.rule.frame(height: 1)
                output
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // A conflict may have been resolved in Finder.
            result = nil
        }
        .task(id: checking ? check : nil) {
            guard checking else { return }
            // Coalesce typing and keep directory scans off the main actor.
            // The writer checks again before creating the first output.
            if let previous = result?.check.request,
               previous.filenamePattern != check.request.filenamePattern ||
               previous.subfolderName != check.request.subfolderName {
                do { try await Task.sleep(for: .milliseconds(120)) }
                catch { return }
            }
            let problem = await Task.detached(priority: .userInitiated) { check.problem }.value
            guard !Task.isCancelled else { return }
            result = (check, problem)
        }
    }

    private var folder: some View {
        let destination = draft.request.destination.path
        return VStack(alignment: .leading, spacing: 9) {
            SectionTitle("Export folder")
            HStack(spacing: 6) {
                folderOption("Use chosen folder", choice: .chosen)
                folderOption("Roll title subfolder", choice: .rollTitle)
                folderOption("Custom subfolder", choice: .custom)
            }
            if draft.folderChoice == .custom {
                TextField("New folder name", text: $draft.customFolder)
                    .textFieldStyle(.plain)
                    .font(FUI.label()).padding(.horizontal, 8).frame(height: 30).consoleField()
            }
            HStack(spacing: 6) {
                RollFolder()
                Text(destination).lineLimit(1).truncationMode(.middle).help(destination)
                Spacer(minLength: 0)
                Button("Change…", action: changeFolder)
                    .buttonStyle(ConsoleKey(height: 25, minWidth: 78, font: FUI.small()))
                    .fixedSize()
                    .accessibilityLabel("Change export location")
                    .help("Choose another location and keep these export settings")
            }
            .font(FUI.small()).foregroundStyle(FUI.muted)
        }
    }

    private var filenames: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                SectionTitle("Filename pattern")
                Spacer()
                Text("Insert at the cursor").font(FUI.small()).foregroundStyle(FUI.muted)
            }
            ExportPatternField(text: $draft.filenamePattern, editor: patternEditor)
                .padding(.horizontal, 7)
                .frame(height: 30)
                .consoleField()
            HStack(spacing: 5) {
                ForEach(ExportPatternTokens.choices) { choice in
                    Button(choice.title) {
                        patternEditor.insert(choice.token, into: $draft.filenamePattern)
                    }
                    .buttonStyle(ConsoleKey(height: 29, font: FUI.command))
                    .help("Insert \(choice.token)")
                }
            }
            HStack(spacing: 10) {
                Text("Example").font(FUI.small(true)).foregroundStyle(FUI.muted)
                Text(draft.example)
                    .font(FUI.code).lineLimit(1)
                    .truncationMode(.middle).help(draft.example)
            }
        }
    }

    private var output: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle("Output")
            HStack(spacing: 22) {
                Toggle("16-bit TIFF", isOn: $draft.wantTIFF)
                Toggle("JPEG", isOn: $draft.wantJPEG)
                Divider().frame(height: 18)
                Toggle("Crop to detected frame", isOn: $draft.cropExport)
            }
            .toggleStyle(.checkbox).font(FUI.label())
        }
    }

    private func folderOption(_ title: String, choice: ExportDraft.FolderChoice) -> some View {
        Button(title) { draft.folderChoice = choice }
            .buttonStyle(ConsoleKey(height: 32, lit: draft.folderChoice == choice,
                                    font: FUI.label(draft.folderChoice == choice)))
    }
}
