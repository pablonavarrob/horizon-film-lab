import AppKit

// Menu bar. Roll and export options live with their corresponding workflow.
@MainActor
final class AppMenus: NSObject, NSMenuItemValidation, NSMenuDelegate {
    private let store: RollStore
    init(store: RollStore) { self.store = store }
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        // A sheet suspends its parent window, but explicit menu targets still
        // need validation so shortcuts cannot start a second roll operation.
        guard !store.isPresentingDialog else { return false }
        switch menuItem.action {
        case #selector(undo): return store.canUndo
        case #selector(redo): return store.canRedo
        case #selector(newRoll), #selector(openRoll), #selector(openRecent(_:)):
            return !store.isProcessing
        case #selector(clearRecents): return store.canManageRecents && store.hasRecentHistory
        case #selector(chooseLCC), #selector(clearLCC): return store.canChangeFlatField
        case #selector(closeRoll): return store.workspace != nil && !store.isProcessing
        case #selector(rotate), #selector(rotateAll), #selector(toggleFocus): return store.current != nil
        case #selector(exportSelected): return store.canExport && store.current != nil
        case #selector(exportAll): return store.canExport
        case #selector(editRollSettings): return store.workspace != nil && !store.isProcessing
        case #selector(reinvertRoll), #selector(generateBorderDebugImages): return store.canReinvertRoll
        case #selector(toggleCarrierMask(_:)):
            return store.canToggleCarrierMask
        case #selector(reinvertFrame): return store.canReinvertFrame
        case #selector(correctRollColour): return store.canCorrectColour
        case #selector(showBorderDebugImages):
            return store.hasBorderDebugImages && !store.diagnosingBorders
        case #selector(setRolloff(_:)):
            return (store.usesPrintLUT || store.usesICCPrintModel) && store.newCurve
        case #selector(setSpan(_:)):
            return store.usesBuiltInPrintModel
        default: return true
        }
    }
    @objc func about() { NSApp.orderFrontStandardAboutPanel(nil) }
    @objc func toggleFocus() { store.toggleFocus() }
    @objc func undo() { store.undo() }
    @objc func redo() { store.redo() }
    @objc func newRoll() { store.newRoll() }
    @objc func openRoll() { store.openPanel() }
    @objc func closeRoll() { store.closeRoll() }

    @objc func openRecent(_ sender: NSMenuItem) {
        guard let u = sender.representedObject as? URL else { return }
        store.accept(u)
    }
    @objc func clearRecents() { store.confirmClearRecents() }
    @objc func exportSelected() { store.exportAll(selectedOnly: true) }
    @objc func exportAll() { store.exportAll() }
    @objc func editRollSettings() { store.editRollDetails() }

    @objc func toggleReview(_ item: NSMenuItem) {
        store.reviewGrid.toggle(); item.state = store.reviewGrid ? .on : .off
    }
    @objc func setGridSize(_ item: NSMenuItem) {
        store.gridSize = item.tag
        for i in item.menu?.items ?? [] where i.tag != 0 { i.state = i.tag == item.tag ? .on : .off }
    }

    @objc func setRolloff(_ item: NSMenuItem) {
        guard let value = item.representedObject as? Double else { return }
        store.highlightRolloff = value
        syncCurveMenu()
    }

    @objc func setSpan(_ item: NSMenuItem) {
        guard let value = item.representedObject as? Double else { return }
        store.printContrast = value
        syncCurveMenu()
    }

    @objc func toggleCurve(_ item: NSMenuItem) {
        store.newCurve.toggle(); item.state = store.newCurve ? .on : .off
        syncCurveMenu()
    }
    @objc func correctRollColour() { store.correctRollColour() }
    @objc func toggleCarrierMask(_ item: NSMenuItem) {
        store.toggleCarrierMask()
        syncRollMenus()
    }
    @objc func generateBorderDebugImages() { store.generateBorderDebugImages() }
    @objc func showBorderDebugImages() { store.showBorderDebugImages() }
    @objc func chooseLCC() { store.chooseLCC() }
    @objc func clearLCC() { store.clearLCC() }
    /// The built-in paper, .cube and ICC profile share a single print stage.
    @objc func setPrintModel(_ item: NSMenuItem) {
        store.printLUTPath = (item.representedObject as? String) ?? ""
        syncPrintMenu()
    }
    @objc func loadLUT() { store.chooseLUT(); syncPrintMenu() }
    @objc func chooseICC() { store.chooseICC(); syncPrintMenu() }

    private var printMenu: NSMenu?
    private var curveMenu: NSMenu?
    private var curveToggleItem: NSMenuItem?
    private var automaticCarrierItem: NSMenuItem?
    private var carrierReinvertItem: NSMenuItem?
    private var reviewItem: NSMenuItem?
    private var gridSizeMenu: NSMenu?
    private var focusItem: NSMenuItem?
    /// Show the transform that loaded successfully, including fallback.
    func syncPrintMenu() {
        guard let m = self.printMenu else { return }
        let lut = store.printLUTPath
        let bundled = Set(PrintLUT.bundled().map(\.path))
        for i in m.items {
            switch i.tag {
            case 1: i.state = store.usesBuiltInPrintModel ? .on : .off
            case 2: i.state = store.usesPrintLUT && !bundled.contains(lut) ? .on : .off
            case 3: i.state = store.usesICCPrintModel ? .on : .off
            default:
                if let p = i.representedObject as? String, !p.isEmpty {
                    i.state = store.usesPrintLUT && p == lut ? .on : .off
                }
            }
        }
        syncCurveMenu()
    }
    func syncCurveMenu() {
        guard let menu = self.curveMenu else { return }
        let externalPrint = store.usesPrintLUT || store.usesICCPrintModel
        self.curveToggleItem?.state = store.newCurve ? .on : .off
        for i in menu.items {
            if i.action == #selector(AppMenus.setRolloff) {
                i.state = (i.representedObject as? Double) == store.highlightRolloff ? .on : .off
                i.isEnabled = externalPrint && store.newCurve
                i.toolTip = "Available with a .cube or ICC print emulation when Shouldered Contrast Curve is on."
            } else if i.action == #selector(AppMenus.setSpan) {
                i.state = (i.representedObject as? Double) == store.printContrast ? .on : .off
                i.isEnabled = store.usesBuiltInPrintModel
                i.toolTip = "Choose Settings → Print Emulation → Horizon RA-4 (built-in)."
            }
        }
    }
    /// The menu delegate refreshes checkmarks on open. AppKit calls
    /// validateMenuItem for availability, including keyboard equivalents.
    func syncRollMenus() {
        self.automaticCarrierItem?.state = store.carrierMaskEnabled ? .on : .off
        self.automaticCarrierItem?.toolTip = store.automaticCarrierDescription
        self.carrierReinvertItem?.title = store.requiresReinversion
            ? "Re-invert Whole Roll to Apply Changes" : "Re-invert Whole Roll"
        self.reviewItem?.state = store.reviewGrid ? .on : .off
        focusItem?.state = store.focusMode ? .on : .off
        for item in self.gridSizeMenu?.items ?? [] {
            item.state = item.tag == store.gridSize ? .on : .off
        }
    }

    @objc func reinvertFrame() { store.reinvert(selectedOnly: true) }
    @objc func reinvertRoll() { store.reinvert(selectedOnly: false) }
    @objc func rotate() { store.rotate() }
    @objc func rotateAll() { store.rotateAll() }

    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu.title == "Open Recent" { populateRecentRolls(menu) }
        if menu.title == "Settings" || menu.title == "View" { syncRollMenus() }
        if menu === printMenu || menu === curveMenu { syncPrintMenu() }
    }

    private func populateRecentRolls(_ menu: NSMenu) {
        menu.removeAllItems()
        for (i, roll) in RollStore.loadRecentOrders().enumerated() {
            let it = NSMenuItem(title: roll.title,
                                action: #selector(AppMenus.openRecent(_:)),
                                keyEquivalent: i < 9 ? String(i + 1) : "")
            it.keyEquivalentModifierMask = [.command, .control]
            it.target = self
            it.representedObject = roll.url
            if !roll.subtitle.isEmpty {
                let title = NSMutableAttributedString(string: roll.title, attributes: [
                    .font: NSFont.menuFont(ofSize: 0)
                ])
                title.append(NSAttributedString(string: "  ·  " + roll.subtitle, attributes: [
                    .font: NSFont.menuFont(ofSize: NSFont.smallSystemFontSize),
                    .foregroundColor: NSColor.secondaryLabelColor
                ]))
                it.attributedTitle = title
            }
            it.toolTip = roll.tooltip
            menu.addItem(it)
        }
        if menu.items.isEmpty {
            let title = store.hasRecentHistory ? "Recent Folders Unavailable" : "No Recent Rolls"
            let none = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
        }
        if store.hasRecentHistory {
            menu.addItem(.separator())
            menu.addItem(item("Clear Recent Folders…", #selector(clearRecents)))
        }
    }

    private func item(_ title: String, _ sel: Selector, _ key: String = "",
              _ mods: NSEvent.ModifierFlags = .command, state: NSControl.StateValue? = nil) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: sel, keyEquivalent: key)
        i.target = self
        i.keyEquivalentModifierMask = mods
        if let state { i.state = state }
        return i
    }

    func build() -> NSMenu {
        let menu = NSMenu()
        addApplicationMenu(to: menu)
        addFileMenu(to: menu)
        addEditMenu(to: menu)
        addViewMenu(to: menu)
        addSettingsMenu(to: menu)
        syncPrintMenu()
        syncRollMenus()
        return menu
    }

    private func addApplicationMenu(to mainMenu: NSMenu) {
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(item("About Horizon", #selector(AppMenus.about)))
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Horizon", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "Quit Horizon", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)
    }

    private func addFileMenu(to mainMenu: NSMenu) {
        let fileItem = NSMenuItem()
        let fileMenu = NSMenu(title: "File")
        fileMenu.addItem(item("Import Roll…", #selector(AppMenus.newRoll), "n"))
        fileMenu.addItem(item("Open Roll…", #selector(AppMenus.openRoll), "o"))
        let rollSettingsItem = item("Roll Settings…", #selector(AppMenus.editRollSettings))
        fileMenu.addItem(rollSettingsItem)
        fileMenu.addItem(item("Close Roll", #selector(AppMenus.closeRoll), "w",
                              [.command, .shift]))
        let recentItem = NSMenuItem(title: "Open Recent", action: nil, keyEquivalent: "")
        let recentMenu = NSMenu(title: "Open Recent")
        recentMenu.delegate = self
        recentItem.submenu = recentMenu
        fileMenu.addItem(recentItem)
        fileMenu.addItem(.separator())
        fileMenu.addItem(item("Rotate", #selector(AppMenus.rotate), "r"))
        fileMenu.addItem(item("Rotate All", #selector(AppMenus.rotateAll), "r",
                              [.command, .shift]))
        fileMenu.addItem(.separator())
        fileMenu.addItem(item("Re-invert Selected Frame", #selector(AppMenus.reinvertFrame)))
        fileMenu.addItem(item("Re-invert Whole Roll", #selector(AppMenus.reinvertRoll)))
        fileMenu.addItem(.separator())
        fileMenu.addItem(item("Export Selected Frame…", #selector(AppMenus.exportSelected), "e"))
        fileMenu.addItem(item("Export All Frames…", #selector(AppMenus.exportAll), "e", [.command, .shift]))
        fileItem.submenu = fileMenu
        fileMenu.delegate = self
        mainMenu.addItem(fileItem)
    }

    private func addEditMenu(to mainMenu: NSMenu) {
        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(item("Undo", #selector(AppMenus.undo), "z"))
        editMenu.addItem(item("Redo", #selector(AppMenus.redo), "z", [.command, .shift]))
        editMenu.addItem(.separator())
        // Route text commands to the field editor in metadata and export sheets.
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenu.addItem(.separator())
        let correctColourItem = item("Correct Roll Colour", #selector(AppMenus.correctRollColour), "k")
        editMenu.addItem(correctColourItem)
        editItem.submenu = editMenu
        editMenu.delegate = self
        mainMenu.addItem(editItem)
    }

    private func addViewMenu(to mainMenu: NSMenu) {
        let viewItem = NSMenuItem()
        let viewMenu = NSMenu(title: "View")
        let review = item("Review Grid", #selector(AppMenus.toggleReview), "g",
                          .command, state: store.reviewGrid ? .on : .off)
        self.reviewItem = review
        viewMenu.addItem(review)
        let grid = NSMenuItem(title: "Review Grid Size", action: nil, keyEquivalent: "")
        let sizes = NSMenu()
        for n in [6, 8, 12] {
            let i = item("\(n) frames", #selector(AppMenus.setGridSize), "", .command,
                         state: store.gridSize == n ? .on : .off)
            i.tag = n
            sizes.addItem(i)
        }
        grid.submenu = sizes
        self.gridSizeMenu = sizes
        viewMenu.addItem(grid)
        let focus = item("Focus Mode", #selector(AppMenus.toggleFocus), "f", [])
        focusItem = focus
        viewMenu.addItem(focus)
        viewItem.submenu = viewMenu
        viewMenu.delegate = self
        mainMenu.addItem(viewItem)
    }

    private func addSettingsMenu(to mainMenu: NSMenu) {
        let setItem = NSMenuItem()
        let setMenu = NSMenu(title: "Settings")
        let carrier = item("Automatic Carrier Handling — Beta", #selector(AppMenus.toggleCarrierMask(_:)),
                           "", .command, state: store.carrierMaskEnabled ? .on : .off)
        carrier.toolTip = store.automaticCarrierDescription
        self.automaticCarrierItem = carrier
        setMenu.addItem(carrier)
        let reinvert = item("Re-invert Whole Roll", #selector(AppMenus.reinvertRoll))
        self.carrierReinvertItem = reinvert
        setMenu.addItem(reinvert)
        let debug = item("Generate Border Debug Images…", #selector(AppMenus.generateBorderDebugImages))
        debug.toolTip = "Generate inspection PNGs without changing the roll or its carrier setting."
        setMenu.addItem(debug)
        let showDebug = item("Show Border Debug Images", #selector(AppMenus.showBorderDebugImages))
        setMenu.addItem(showDebug)
        setMenu.addItem(.separator())
        let curveItem = NSMenuItem(title: "Curve", action: nil, keyEquivalent: "")
        let curveMenu = NSMenu()
        let shouldered = item("Shouldered Contrast Curve", #selector(AppMenus.toggleCurve),
                              "", .command, state: store.newCurve ? .on : .off)
        self.curveToggleItem = shouldered
        curveMenu.addItem(shouldered)
        curveMenu.addItem(.separator())
        func addChoices(_ title: String, _ choices: [Paper.CurveChoice], action: Selector) {
            let heading = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            heading.isEnabled = false
            curveMenu.addItem(heading)
            for choice in choices {
                let option = item("   " + choice.label, action)
                option.representedObject = choice.value
                curveMenu.addItem(option)
            }
        }
        addChoices("Highlight Rolloff  (ICC / .cube)", Paper.rolloffChoices, action: #selector(setRolloff))
        curveMenu.addItem(.separator())
        addChoices("Print Contrast  (built-in RA-4)", Paper.contrastChoices, action: #selector(setSpan))
        curveItem.submenu = curveMenu
        curveMenu.delegate = self
        self.curveMenu = curveMenu

        setMenu.addItem(curveItem)

        setMenu.addItem(.separator())
        let pmItem = NSMenuItem(title: "Print Emulation", action: nil, keyEquivalent: "")
        let pmMenu = NSMenu()
        let builtin = item("Horizon RA-4 (built-in)", #selector(AppMenus.setPrintModel), "",
                           .command, state: store.usesBuiltInPrintModel ? .on : .off)
        builtin.representedObject = ""
        builtin.tag = 1
        pmMenu.addItem(builtin)
        for u in PrintLUT.bundled() {
            let i = item(u.deletingPathExtension().lastPathComponent,
                         #selector(AppMenus.setPrintModel), "", .command,
                         state: store.usesPrintLUT && store.printLUTPath == u.path ? .on : .off)
            i.representedObject = u.path
            pmMenu.addItem(i)
        }
        pmMenu.addItem(.separator())
        let cubeOn = item("Load .cube…", #selector(AppMenus.loadLUT))
        cubeOn.tag = 2
        pmMenu.addItem(cubeOn)
        let iccOn = item("Load ICC Print Emulation…", #selector(AppMenus.chooseICC), "i")
        iccOn.tag = 3
        pmMenu.addItem(iccOn)
        self.printMenu = pmMenu
        pmMenu.delegate = self
        pmItem.submenu = pmMenu
        setMenu.addItem(pmItem)
        setMenu.addItem(.separator())
        let advanced = NSMenuItem(title: "Advanced", action: nil, keyEquivalent: "")
        let advancedMenu = NSMenu()
        advancedMenu.addItem(item("Choose Flat-Field Reference…", #selector(AppMenus.chooseLCC), "l"))
        advancedMenu.addItem(item("Detect Flat Fields in Roll", #selector(AppMenus.clearLCC)))
        advanced.submenu = advancedMenu
        setMenu.addItem(advanced)
        setItem.submenu = setMenu
        setMenu.delegate = self
        mainMenu.addItem(setItem)
    }
}
