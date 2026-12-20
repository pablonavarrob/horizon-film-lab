import AppKit
import SwiftUI

@MainActor
struct RollMetadataFields: View {
    @Binding var metadata: RollMetadata
    @FocusState private var focusedField: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            InstrumentTitle("Photographic details")
            field("Roll title", $metadata.title, hint: "Name this roll")
            HStack(spacing: 12) {
                CatalogField("Film stock", value: stockBinding,
                             hint: "Choose film", groups: FilmChoices.stocks)
                CatalogField("Film format", value: $metadata.format,
                             hint: "Choose", groups: FilmChoices.formats).frame(width: 114)
                if FilmStockCatalog.boxISO(for: metadata.stock) != nil {
                    readOnlyValue("Box ISO", metadata.boxISO).frame(width: 84)
                } else {
                    CatalogField("Box ISO", value: boxISOBinding,
                                 hint: "Unset", groups: FilmChoices.speeds).frame(width: 84)
                }
                CatalogField("Shot at EI", value: shootingEIBinding,
                             hint: "Box speed", groups: FilmChoices.speeds,
                             resetTitle: "Box speed").frame(width: 110)
            }
            HStack(spacing: 12) {
                field("Film camera", $metadata.filmCamera, hint: "Camera body")
                field("Film lens", $metadata.filmLens, hint: "Lens / focal length")
            }
            HStack(spacing: 12) {
                PhotoDateField(value: $metadata.photographDate)
                field("Location", $metadata.location, hint: "Place")
            }
            field("Development notes", $metadata.developmentNotes,
                  hint: "Lab, chemistry, push / pull…")
        }
    }

    private var stockBinding: Binding<String> {
        Binding(get: { metadata.stock },
                set: {
                    var updated = metadata
                    updated.selectFilmStock($0)
                    metadata = updated
                })
    }

    private var boxISOBinding: Binding<String> {
        Binding(get: { metadata.boxISO },
                set: {
                    var updated = metadata
                    updated.setBoxISO($0)
                    metadata = updated
                })
    }

    private var shootingEIBinding: Binding<String> {
        Binding(get: {
            metadata.shootingEI.isEmpty
                ? metadata.boxISO : metadata.shootingEI
        }, set: {
            var updated = metadata
            updated.setShootingEI($0)
            metadata = updated
        })
    }

    private func readOnlyValue(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(FUI.small(true)).foregroundStyle(FUI.muted)
            Text(value.isEmpty ? "—" : value)
                .font(FUI.label())
                .foregroundStyle(FUI.ink)
                .frame(maxWidth: .infinity, minHeight: 30, maxHeight: 30,
                       alignment: .center)
                .consoleField(readOnly: true)
                .accessibilityLabel(title)
                .accessibilityValue(value)
                .help("Box speed supplied by the selected film stock")
        }
    }

    private func field(_ title: String, _ value: Binding<String>, hint: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(FUI.small(true)).foregroundStyle(FUI.muted)
            TextField(title, text: value,
                      prompt: Text(hint).foregroundColor(FUI.hint))
                .textFieldStyle(.plain)
                .font(FUI.label())
                .padding(.horizontal, 8)
                .frame(height: 30)
                .consoleField(focused: focusedField == title)
                .focused($focusedField, equals: title)
                .accessibilityLabel(title)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

}

private struct CatalogGroup: Identifiable {
    let title: String
    let values: [String]
    var id: String { title }
}

private enum FilmChoices {
    static let stocks: [CatalogGroup] = FilmStockCatalog.groups.map {
        CatalogGroup(title: $0.title, values: $0.stocks.map(\.name))
    }

    static let formats: [CatalogGroup] = [
        .init(title: "Film format", values: [
            "110", "35 mm", "35 mm half-frame", "120", "120 6×4.5",
            "120 6×6", "120 6×7", "120 6×9", "220", "4×5 in", "8×10 in"
        ])
    ]

    /// Standard full and third-stop ISO/EI values. A custom value remains
    /// available for pushed film or a rating outside this range.
    static let speeds: [CatalogGroup] = [
        .init(title: "ISO / EI", values: [
            "3", "4", "5", "6", "8", "10", "12", "16", "20", "25",
            "32", "40", "50", "64", "80", "100", "125", "160", "200",
            "250", "320", "400", "500", "640", "800", "1000", "1250",
            "1600", "2000", "2500", "3200", "4000", "5000", "6400",
            "8000", "10000", "12800", "16000", "20000", "25600"
        ])
    ]
}

/// A native menu keeps selection reliable inside the roll sheet.
/// Custom… accepts any value outside the catalog.
private struct CatalogField: View {
    let title: String
    @Binding var value: String
    let hint: String
    let groups: [CatalogGroup]
    let resetTitle: String
    @State private var showingCustom = false
    @State private var customText = ""
    @FocusState private var customFocused: Bool

    init(_ title: String, value: Binding<String>, hint: String,
         groups: [CatalogGroup], resetTitle: String = "Unset") {
        self.title = title; self._value = value; self.hint = hint
        self.groups = groups; self.resetTitle = resetTitle
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(FUI.small(true)).foregroundStyle(FUI.muted)
            NativeCatalogMenu(title: title, value: $value, hint: hint,
                              groups: groups, resetTitle: resetTitle) {
                    customText = value
                    showingCustom = true
            }
            .frame(maxWidth: .infinity, minHeight: 30, maxHeight: 30,
                   alignment: .leading)
            .consoleField()
            .popover(isPresented: $showingCustom, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Custom \(title.lowercased())").font(FUI.label(true))
                    TextField(title, text: $customText)
                        .textFieldStyle(.plain)
                        .font(FUI.label())
                        .padding(8)
                        .consoleField()
                        .focused($customFocused)
                    HStack {
                        Spacer()
                        Button("Cancel") { showingCustom = false }
                            .buttonStyle(ConsoleKey(height: 28, minWidth: 65))
                        Button("Use Custom") {
                            value = customText.trimmingCharacters(in: .whitespacesAndNewlines)
                            showingCustom = false
                        }
                        .buttonStyle(StartButton(height: 28, minWidth: 130))
                    }
                }
                .padding(12)
                .frame(width: 250)
                .background(FUI.silver)
                .environment(\.colorScheme, .light)
                .onAppear { customFocused = true }
            }
            .accessibilityLabel(title)
            .accessibilityValue(value.isEmpty ? "Unset" : value)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

}

private struct NativeCatalogMenu: NSViewRepresentable {
    let title: String
    @Binding var value: String
    let hint: String
    let groups: [CatalogGroup]
    let resetTitle: String
    let onCustom: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(frame: .zero)
        button.cell = InsetCatalogButtonCell(textCell: "")
        button.target = context.coordinator
        button.action = #selector(Coordinator.open(_:))
        button.isBordered = false
        button.alignment = .left
        button.font = NSFont(name: "Tahoma", size: 13) ?? NSFont.controlContentFont(ofSize: 13)
        button.image = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)
        button.imagePosition = .imageRight
        button.cell?.lineBreakMode = .byTruncatingTail
        button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        button.setContentHuggingPriority(.defaultLow, for: .horizontal)
        button.setAccessibilityLabel(title)
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) {
        context.coordinator.parent = self
        button.title = value.isEmpty ? hint : value
        button.contentTintColor = value.isEmpty
            ? NSColor(FUI.hint) : NSColor(FUI.ink)
        button.setAccessibilityValue(value.isEmpty ? "Unset" : value)
    }

    @MainActor
    final class Coordinator: NSObject {
        var parent: NativeCatalogMenu
        private var wantsCustom = false

        init(_ parent: NativeCatalogMenu) { self.parent = parent }

        @objc func open(_ sender: NSButton) {
            wantsCustom = false
            let menu = buildMenu()
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height),
                       in: sender)
            sender.title = parent.value.isEmpty ? parent.hint : parent.value
            if wantsCustom { parent.onCustom() }
        }

        fileprivate func buildMenu() -> NSMenu {
            let menu = NSMenu()
            let reset = item(parent.resetTitle, value: "")
            reset.state = parent.value.isEmpty ? .on : .off
            menu.addItem(reset)
            menu.addItem(.separator())
            if parent.groups.count == 1, let group = parent.groups.first {
                addChoices(group.values, to: menu)
            } else {
                for group in parent.groups {
                    let submenu = NSMenu(title: group.title)
                    addChoices(group.values, to: submenu)
                    let heading = NSMenuItem(title: group.title, action: nil,
                                             keyEquivalent: "")
                    heading.submenu = submenu
                    menu.addItem(heading)
                }
            }
            menu.addItem(.separator())
            let custom = NSMenuItem(title: "Custom…", action: #selector(useCustom),
                                    keyEquivalent: "")
            custom.target = self
            menu.addItem(custom)
            return menu
        }

        private func addChoices(_ choices: [String], to menu: NSMenu) {
            for choice in choices {
                let option = item(choice, value: choice)
                option.state = parent.value == choice ? .on : .off
                menu.addItem(option)
            }
        }

        private func item(_ title: String, value: String) -> NSMenuItem {
            let option = NSMenuItem(title: title, action: #selector(select(_:)),
                                    keyEquivalent: "")
            option.target = self
            option.representedObject = value
            return option
        }

        @objc private func select(_ sender: NSMenuItem) {
            guard let value = sender.representedObject as? String else { return }
            parent.value = value
        }

        @objc private func useCustom() {
            wantsCustom = true
        }
    }
}

/// The entire button remains clickable; only its drawn title and chevron are
/// inset from the field border, matching the surrounding text fields.
private final class InsetCatalogButtonCell: NSButtonCell {
    override func titleRect(forBounds rect: NSRect) -> NSRect {
        let title = super.titleRect(forBounds: rect)
        return NSRect(x: title.minX + 8, y: title.minY,
                      width: max(0, title.width - 16), height: title.height)
    }

    override func imageRect(forBounds rect: NSRect) -> NSRect {
        super.imageRect(forBounds: rect).offsetBy(dx: -8, dy: 0)
    }
}

/// The popover uses a native calendar for exact dates and month/year controls
/// for partial dates. Opening it does not write a date: an old free-text value
/// survives until the operator presses Use Date.
private struct PhotoDateField: View {
    @Binding var value: String
    @State private var showingCalendar = false
    @State private var selectedDate = Date()
    @State private var precision: PhotoDate.Precision = .day
    @State private var selectedMonth = 1
    @State private var yearText = ""

    private var monthNames: [String] {
        var calendar = PhotoDate.calendar()
        calendar.locale = .current
        return calendar.monthSymbols
    }
    private var currentYear: Int { PhotoDate.calendar().component(.year, from: Date()) }
    private var validYear: Int? {
        guard let year = Int(yearText), (1...9999).contains(year) else { return nil }
        return year
    }

    private func components(of date: Date) -> DateComponents {
        PhotoDate.calendar().dateComponents([.year, .month, .day], from: date)
    }

    private func date(year: Int, month: Int, day: Int = 1) -> Date? {
        PhotoDate.calendar().date(from: DateComponents(year: year, month: month,
                                                       day: day, hour: 12))
    }

    private func openCalendar() {
        let saved = PhotoDate.parseSelection(value)
        let date = saved?.date ?? Date()
        let parts = components(of: date)
        selectedDate = date
        selectedMonth = parts.month ?? 1
        yearText = String(parts.year ?? currentYear)
        precision = saved?.precision ?? .day
        showingCalendar = true
    }

    private func changePrecision(to next: PhotoDate.Precision) {
        guard next != precision else { return }
        if precision == .day {
            let parts = components(of: selectedDate)
            selectedMonth = parts.month ?? selectedMonth
            yearText = String(parts.year ?? currentYear)
        } else if next == .day, let year = validYear,
                  let first = date(year: year, month: selectedMonth),
                  let days = PhotoDate.calendar().range(of: .day, in: .month, for: first) {
            let originalDay = components(of: selectedDate).day ?? 1
            selectedDate = date(year: year, month: selectedMonth,
                                day: min(originalDay, days.count)) ?? first
        }
        precision = next
    }

    private func commit() {
        let chosen: Date
        if precision == .day {
            chosen = selectedDate
        } else {
            guard let year = validYear,
                  let partial = date(year: year,
                                     month: precision == .month ? selectedMonth : 1) else { return }
            chosen = partial
        }
        value = PhotoDate.serialize(chosen, precision: precision)
        showingCalendar = false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Photograph date").font(FUI.small(true))
                .foregroundStyle(FUI.muted)
            Button {
                openCalendar()
            } label: {
                HStack(spacing: 4) {
                    Text(value.isEmpty ? "Choose a date" : value)
                        .foregroundStyle(value.isEmpty ? FUI.hint : FUI.ink)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: "calendar")
                        .font(.system(size: 11))
                        .foregroundStyle(FUI.ink.opacity(0.65))
                }
                .font(FUI.label())
                .padding(.horizontal, 8)
                .frame(height: 30)
                .consoleField()
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showingCalendar, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Photograph date").font(FUI.label(true))
                    if !value.isEmpty && PhotoDate.parseSelection(value) == nil {
                        Text("Existing: \(value)").font(FUI.small())
                            .foregroundStyle(FUI.ink.opacity(0.7))
                    }
                    HStack(spacing: 4) {
                        Button("Date") { changePrecision(to: .day) }
                            .buttonStyle(ConsoleKey(height: 28, lit: precision == .day))
                        Button("Month & year") { changePrecision(to: .month) }
                            .buttonStyle(ConsoleKey(height: 28, lit: precision == .month))
                        Button("Year only") { changePrecision(to: .year) }
                            .buttonStyle(ConsoleKey(height: 28, lit: precision == .year))
                    }
                    if precision == .day {
                        DatePicker("Photograph date", selection: $selectedDate,
                                   displayedComponents: .date)
                            .datePickerStyle(.graphical)
                            .labelsHidden()
                            .frame(maxWidth: .infinity)
                            .environment(\.calendar, PhotoDate.calendar())
                            .environment(\.timeZone, TimeZone.current)
                    } else {
                        HStack(spacing: 8) {
                            if precision == .year { Spacer(minLength: 0) }
                            if precision == .month {
                                Menu {
                                    ForEach(1...12, id: \.self) { month in
                                        Button(monthNames[month - 1]) { selectedMonth = month }
                                    }
                                } label: {
                                    Text(monthNames[selectedMonth - 1])
                                        .font(FUI.label()).lineLimit(1)
                                }
                                .menuStyle(.borderlessButton)
                                .frame(maxWidth: .infinity, minHeight: 30, maxHeight: 30,
                                       alignment: .leading)
                                .consoleField()
                                .accessibilityLabel("Month")
                            }
                            TextField("Year", text: $yearText)
                                .textFieldStyle(.plain)
                                .font(FUI.label())
                                .padding(.horizontal, 8)
                                .frame(width: 72, height: 30)
                                .consoleField()
                                .accessibilityLabel("Year")
                            Stepper("Year", value: Binding(
                                get: { validYear ?? (components(of: selectedDate).year ?? currentYear) },
                                set: { yearText = String($0) }), in: 1...9999)
                                .labelsHidden()
                                .help("Increase or decrease the year")
                            if precision == .year { Spacer(minLength: 0) }
                        }
                        if validYear == nil {
                            Text("Enter a year from 1 to 9999.")
                                .font(FUI.small()).foregroundStyle(FUI.inkRed)
                        }
                    }
                    HStack {
                        if !value.isEmpty {
                            Button("Clear") { value = ""; showingCalendar = false }
                                .buttonStyle(ConsoleKey(height: 28, minWidth: 60))
                        }
                        Spacer()
                        Button("Cancel") { showingCalendar = false }
                            .buttonStyle(ConsoleKey(height: 28, minWidth: 65))
                        Button("Use Date", action: commit)
                            .buttonStyle(StartButton(height: 28, minWidth: 90))
                            .disabled(precision != .day && validYear == nil)
                    }
                }
                .padding(12)
                .frame(width: 355)
                .background(FUI.silver)
                .environment(\.colorScheme, .light)
            }
            .accessibilityLabel("Photograph date")
            .accessibilityValue(value.isEmpty ? "Unset" : value)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
