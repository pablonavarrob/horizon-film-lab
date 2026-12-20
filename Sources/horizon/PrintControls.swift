import AppKit
import UniformTypeIdentifiers

/// Preserve the existing preference keys. Older installations can have
/// both set, in which case the renderer historically gave the ICC priority.
enum PrintSelection {
    case paper
    case lut(String)
    case icc(String)

    var lutPath: String {
        if case .lut(let path) = self { return path }
        return ""
    }

    var iccPath: String {
        if case .icc(let path) = self { return path }
        return ""
    }

    static var saved: Self {
        let defaults = UserDefaults.standard
        if let icc = defaults.string(forKey: "iccOnly"), !icc.isEmpty { return .icc(icc) }
        if let lut = defaults.string(forKey: "printLUT"), !lut.isEmpty { return .lut(lut) }
        return .paper
    }

    func save() {
        UserDefaults.standard.set(lutPath, forKey: "printLUT")
        UserDefaults.standard.set(iccPath, forKey: "iccOnly")
    }
}

extension RollStore {
    /// A missing or incompatible profile falls back to the built-in controls.
    var usesICCPrintModel: Bool { Paper.outputICC != nil }
    var usesPrintLUT: Bool { Paper.outputICC == nil && Paper.printLUT != nil }
    var usesBuiltInPrintModel: Bool { Paper.outputICC == nil && Paper.printLUT == nil }

    func applyPrintModel(_ selection: PrintSelection) {
        Paper.outputICC = nil
        Paper.printLUT = nil
        do {
            switch selection {
            case .paper: break
            case .lut(let path):
                Paper.printLUT = try PrintLUT.load(URL(fileURLWithPath: path))
            case .icc(let path):
                Paper.outputICC = try ICCOnly.Transform.loadPrint(URL(fileURLWithPath: path))
            }
            status = "Print model · \(Paper.modelName)"
        } catch {
            status = "Using built-in RA-4. \(error.localizedDescription)"
        }
        refreshPrint()
    }

    func chooseLUT() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "cube") ?? .data]
        panel.prompt = "Use this LUT"
        panel.message = "Choose a .cube film-print LUT with Cineon log input"
        if panel.runModal() == .OK, let url = panel.url { printLUTPath = url.path }
    }

    func chooseICC() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "icc") ?? .data,
                                     UTType(filenameExtension: "icm") ?? .data]
        panel.prompt = "Use this profile"
        panel.message = "Choose an ICC print emulation for positive scans"
        if panel.runModal() == .OK, let url = panel.url { iccPath = url.path }
    }

    // MARK: - Flat-field reference

    var lccURLs: [URL] { lccPaths.map { URL(fileURLWithPath: $0) } }
    var lccLabel: String {
        lccPaths.isEmpty ? "none"
            : "\(lccPaths.count) file\(lccPaths.count == 1 ? "" : "s")"
    }

    func chooseLCC() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Use as LCC"
        panel.message = "Choose the flat-field capture(s) — one per LED for a trichromatic rig"
        panel.allowedContentTypes = [.tiff, .png, .rawImage]
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        do {
            var files: [URL] = []
            for url in panel.urls {
                if try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
                    files += try CaptureDecoder.files(in: url)
                } else if CaptureDecoder.isSupported(url) {
                    files.append(url)
                }
            }
            guard !files.isEmpty else { throw Err("Choose at least one supported flat-field capture.") }
            if workspace != nil { _ = try Invert.flatGroups(files, layout: captureMode) }
            stageFlatField(files)
        } catch {
            status = "Flat field unchanged. \(error.localizedDescription)"
        }
    }

    func clearLCC() { stageFlatField([]) }
}
