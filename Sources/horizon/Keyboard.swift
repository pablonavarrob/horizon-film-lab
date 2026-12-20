import AppKit

/// Minilab operation is keyboard-driven — that is what makes it fast. A local
/// NSEvent monitor is more predictable here than scattering .onKeyPress across
/// views, and it keeps the mapping in one readable place.
@MainActor
func installKeyMonitor(_ store: RollStore) {
    // B held down shows the uncorrected frame. keyUp is monitored separately so
    // it behaves like a held button rather than a toggle.
    NSEvent.addLocalMonitorForEvents(matching: .keyUp) { ev in
        if ev.charactersIgnoringModifiers?.lowercased() == "b", store.showBefore {
            store.showBefore = false; return nil
        }
        return ev
    }
    NSEvent.addLocalMonitorForEvents(matching: .keyDown) { ev in
        if store.isPresentingDialog || NSApp.modalWindow != nil
            || NSApp.keyWindow?.sheetParent != nil || NSApp.mainWindow?.attachedSheet != nil
            || NSApp.keyWindow?.firstResponder is NSTextView { return ev }
        let shift = ev.modifierFlags.contains(.shift)
        if !ev.modifierFlags.contains(.command),
           ev.charactersIgnoringModifiers?.lowercased() == "b" {
            if !store.showBefore { store.showBefore = true }
            return nil
        }
        let big = shift ? 3 : 1
        // Leave other Command shortcuts to the menu and responder chain.
        if ev.modifierFlags.contains(.command) {
            switch ev.charactersIgnoringModifiers?.lowercased() {
            case "c": store.copyEdit(); return nil
            case "v": store.pasteEdit(); return nil
            default: return ev             // hand every other Command key onward
            }
        }
        if ev.keyCode == 53, store.focusMode {
            store.focusMode = false
            return nil
        }
        switch ev.charactersIgnoringModifiers?.lowercased() {
        case "f" where ev.modifierFlags.intersection([.control, .option, .shift]).isEmpty:
            if !ev.isARepeat { store.toggleFocus() }
            return nil
        case "7": store.bump(cyan: +big); return nil
        case "4": store.bump(cyan: -big); return nil
        case "8": store.bump(magenta: +big); return nil
        case "5": store.bump(magenta: -big); return nil
        case "9": store.bump(yellow: +big); return nil
        case "6": store.bump(yellow: -big); return nil
        case "n": store.resetDensity(); return nil
        case "k": store.resetColour(); return nil
        case "h": store.hold(); return nil
        case "r": shift ? store.rotateAll() : store.rotate(); return nil
        default: break
        }
        switch ev.keyCode {
        case 126: store.bump(density: +big); return nil     // up   = +D = darker
        case 125: store.bump(density: -big); return nil     // down = -D = lighter
        case 123: store.step(-1); return nil                // left
        case 124: store.step(+1); return nil                // right
        // Keep F1–F6 in the same order as the bottom strip.
        case 122:
            if store.canReinvertFrame { store.reinvert(selectedOnly: true) }
            return nil
        case 120: shift ? store.rotateAll() : store.rotate(); return nil   // F2 rotate
        case 99:  store.rotateAll(); return nil             // F3 rotate roll
        case 118: store.copyEdit(); return nil              // F4
        case 96:  store.pasteEdit(); return nil             // F5
        case 97:  store.pasteAll(); return nil              // F6
        default: return ev
        }
    }
}
