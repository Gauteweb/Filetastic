import AppKit
import SwiftUI

@MainActor
struct DialogButton {
    let text: String
    var color: Color? = nil
    var enabled = true
    /// Knappen lukker dialogen (før [action] kjøres).
    var closes = false
    let action: () -> Void

    static func close(_ text: String = L("close")) -> DialogButton {
        DialogButton(text: text, closes: true) {}
    }
}

private struct HeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// Rullbart område som er akkurat så høyt som innholdet, men ikke høyere enn [maxHeight].
struct AutoHeightScroll<Content: View>: View {
    var maxHeight: CGFloat = 520
    @ViewBuilder let content: Content
    @ViewState private var height: CGFloat = 0

    var body: some View {
        ScrollView {
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(GeometryReader { g in Color.clear.preference(key: HeightKey.self, value: g.size.height) })
        }
        .scrollContentBackground(.hidden)
        .frame(height: min(max(height, 1), maxHeight))
        .onPreferenceChange(HeightKey.self) { height = $0 }
    }
}

private struct DialogContentHeightKey: EnvironmentKey {
    static let defaultValue: CGFloat = 520
}

extension EnvironmentValues {
    /// Hvor høyt innholdet i en dialog kan bli før det ruller (følger vindusstørrelsen).
    var dialogContentHeight: CGFloat {
        get { self[DialogContentHeightKey.self] }
        set { self[DialogContentHeightKey.self] = newValue }
    }
}

/// Dialog i temaets stil: flate med tynn kantlinje, tittel i overskriftsfargen og tekstknapper nederst.
struct PDialog<Content: View>: View {
    let title: String
    var buttons: [DialogButton]
    var width: CGFloat = 420
    @ViewBuilder let content: Content
    @Environment(Browser.self) private var browser
    @Environment(\.dialogContentHeight) private var contentHeight

    init(_ title: String, buttons: [DialogButton], width: CGFloat = 420, @ViewBuilder content: () -> Content) {
        self.title = title
        self.buttons = buttons
        self.width = width
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title)
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(PT.topBarText)
                .lineLimit(2)
                .truncationMode(.middle)
            AutoHeightScroll(maxHeight: contentHeight) { content }
            HStack(spacing: 4) {
                Spacer()
                ForEach(Array(buttons.enumerated()), id: \.offset) { _, b in
                    PTextButton(text: b.text, color: b.color, enabled: b.enabled) {
                        if b.closes { browser.ui.dismissDialog() }
                        b.action()
                    }
                }
            }
        }
        .font(.system(size: PF.body))
        .padding(22)
        .frame(width: width)
        .background(PT.fg)
        .pBorder(PT.border)
    }
}

// MARK: - Tema

/// Velg fargetema (de samme fem som i FediMactastic), bakgrunnsbilde og tekststørrelse. Kolonnen til høyre
/// i Innstillinger. Endringene tas i bruk med en gang og huskes.
struct ThemeSettings: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("theme_title")).bold().foregroundStyle(PT.text)
            VStack(spacing: 8) {
                ForEach(AppTheme.allCases) { theme in
                    let active = theme == ThemeManager.shared.theme
                    HStack(spacing: 12) {
                        swatch(theme.colors)
                        Text(theme.label)
                            .fontWeight(active ? .bold : .regular)
                            .foregroundStyle(PT.text)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if active {
                            Image(systemName: "checkmark").font(.system(size: 16, weight: .bold)).foregroundStyle(PT.topBarText)
                        }
                    }
                    .padding(8)
                    .pBorder(active ? PT.border : PT.border.opacity(0.35))
                    .contentShape(Rectangle())
                    .onTapGesture { ThemeManager.shared.theme = theme }
                }
            }
            BackgroundImageToggle().padding(.top, 8)
            FontSizeSlider()
        }
    }

    /// Liten forhåndsvisning av et tema: bakgrunn med en flate, en knapp og overskriftsfargen.
    private func swatch(_ c: PtColors) -> some View {
        HStack(spacing: 4) {
            ForEach([c.fg, c.link, c.topBarText], id: \.argb) { fill in
                Rectangle().fill(fill.color).frame(width: 14, height: 14).pBorder(c.border.color)
            }
        }
        .padding(6)
        .background(c.bg.color)
        .pBorder(c.border.color)
    }
}

/// Bryter for bakgrunnsbildet. Endringen vises med en gang bak dialogen.
private struct BackgroundImageToggle: View {
    var body: some View {
        let tm = ThemeManager.shared
        VStack(alignment: .leading, spacing: 8) {
            PDivider(color: PT.border.opacity(0.5))
            HStack {
                Text(L("show_background_image")).bold().foregroundStyle(PT.text)
                Spacer()
                Toggle(L("show_background_image"), isOn: Binding(get: { tm.showBackgroundImage }, set: { tm.showBackgroundImage = $0 }))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(PT.link)
            }
        }
    }
}

/// Glider for tekststørrelsen i fillisten. Endringen vises med en gang bak dialogen.
private struct FontSizeSlider: View {
    var body: some View {
        let tm = ThemeManager.shared
        let scale = Binding(get: { tm.fontScale }, set: { tm.fontScale = ($0 * 20).rounded() / 20 })
        VStack(alignment: .leading, spacing: 8) {
            PDivider(color: PT.border.opacity(0.5))
            HStack {
                Text(L("font_size")).bold().foregroundStyle(PT.text)
                Spacer()
                Text("\(Int((tm.fontScale * 100).rounded())) %").foregroundStyle(PT.muted).monospacedDigit()
            }
            HStack(spacing: 10) {
                Text("A").font(.system(size: 12, weight: .semibold)).foregroundStyle(PT.link)
                Slider(value: scale, in: ThemeManager.fontScaleRange, step: 0.05)
                    .tint(PT.link)
                Text("A").font(.system(size: 20, weight: .semibold)).foregroundStyle(PT.link)
            }
            HStack {
                Spacer()
                PTextButton(text: L("font_reset"), enabled: tm.fontScale != 1) { tm.fontScale = 1 }
            }
        }
    }
}

// MARK: - Om

struct AboutDialog: View {
    var body: some View {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "–"
        PDialog(L("app_name"), buttons: [.close()]) {
            VStack(alignment: .leading, spacing: 12) {
                Text(L("about_text")).foregroundStyle(PT.text).fixedSize(horizontal: false, vertical: true)
                Text(L("about_version", version)).foregroundStyle(PT.text)
                Text("Copyright © 2026 Gaute Holmin. GPL-3.0-or-later.").foregroundStyle(PT.muted).font(.system(size: PF.small))
            }
        }
    }
}

// MARK: - Navn (endre navn, ny mappe)

/// Dialog med ett navnefelt. [onSubmit] gir en feilmelding, eller nil når det gikk bra.
private struct NameDialog: View {
    let title: String
    let initial: String
    let confirm: String
    let onSubmit: (String) -> String?
    @ViewState private var text = ""
    @ViewState private var error: String?
    @FocusState private var focused: Bool
    @Environment(Browser.self) private var b

    var body: some View {
        PDialog(title, buttons: [
            .close(L("cancel")),
            DialogButton(text: confirm, enabled: !text.trimmingCharacters(in: .whitespaces).isEmpty) { submit() },
        ]) {
            VStack(alignment: .leading, spacing: 8) {
                PField(placeholder: L("name"), text: $text, onSubmit: submit, focused: $focused)
                if let error {
                    Text(error).foregroundStyle(PT.red).font(.system(size: PF.small)).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(1)
        }
        .onAppear {
            text = initial
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                focused = true
                selectBaseName()
            }
        }
    }

    /// Marker navnet uten filendelsen, som i Finder.
    private func selectBaseName() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            guard let tv = NSApp.keyWindow?.firstResponder as? NSTextView else { return }
            let ext = (initial as NSString).pathExtension
            let len = ext.isEmpty ? (initial as NSString).length : (initial as NSString).length - (ext as NSString).length - 1
            tv.setSelectedRange(NSRange(location: 0, length: max(0, len)))
        }
    }

    private func submit() {
        if let e = onSubmit(text) {
            error = e
        } else {
            b.ui.dismissDialog()
        }
    }
}

extension Browser {
    func presentRename(_ item: FileItem) {
        ui.present(NameDialog(title: L("rename_title"), initial: item.name, confirm: L("rename_confirm")) { [weak self] in
            self?.rename(item, to: $0)
        })
    }

    func presentNewFolder() {
        ui.present(NameDialog(title: L("new_folder_title"), initial: L("new_folder_default"), confirm: L("new_folder_confirm")) { [weak self] in
            self?.createFolder(named: $0)
        })
    }

    /// Spør før filer slettes permanent (⇧⌦). Escape eller «Avbryt» lar filene være.
    func presentDeletePermanently(_ items: [FileItem]) {
        guard !items.isEmpty else { return }
        let message = items.count == 1 ? L("delete_one", items[0].name) : L("delete_many", items.count)
        ui.present(PDialog(L("delete_title"), buttons: [
            .close(L("cancel")),
            DialogButton(text: L("delete_confirm"), color: PT.red, closes: true) { [weak self] in
                self?.deletePermanently(items)
            },
        ]) {
            Text(message).foregroundStyle(PT.text).fixedSize(horizontal: false, vertical: true)
        })
    }

    /// Spør før papirkurven tømmes. Er den tom (og vi kan se det), sier vi bare fra.
    func presentEmptyTrash() {
        let count = trashItemCount()
        if count == 0 {
            ui.toast(L("toast_trash_already_empty"))
            return
        }
        let message = count.map { L("empty_trash_many", $0) } ?? L("empty_trash_unknown")
        ui.present(PDialog(L("empty_trash_title"), buttons: [
            .close(L("cancel")),
            DialogButton(text: L("empty_trash_confirm"), color: PT.red, closes: true) { [weak self] in
                self?.emptyTrash()
            },
        ]) {
            Text(message).foregroundStyle(PT.text).fixedSize(horizontal: false, vertical: true)
        })
    }

    /// Spør før mapper i et git-repo flyttes med dra og slipp (se drop).
    func presentConfirmMove(_ urls: [URL], to dest: URL) {
        let names = urls.map { FileManager.default.displayName(atPath: $0.path) }
        let what = names.count == 1 ? "«\(names[0])»" : Lp("move_confirm_items", names.count)
        let target = FileManager.default.displayName(atPath: dest.path)
        ui.present(PDialog(L("move_confirm_title"), buttons: [
            .close(L("cancel")),
            DialogButton(text: L("move_confirm_button"), closes: true) { [weak self] in
                self?.transfer(urls, to: dest, move: true)
            },
        ]) {
            VStack(alignment: .leading, spacing: 8) {
                Text(L("move_confirm_text", what, target)).foregroundStyle(PT.text).fixedSize(horizontal: false, vertical: true)
                Text(L("move_confirm_hint"))
                    .font(.system(size: PF.small))
                    .foregroundStyle(PT.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        })
    }

    func presentInfo(_ item: FileItem) {
        ui.present(FileInfoDialog(item: item))
    }

    /// Gi et sted i sidepanelet eget navn og symbol, i favorittenes sett eller i settet til [agent] sine prosjekter.
    func presentCustomizePlace(_ place: Place, agent: Agent?) {
        ui.present(PlaceDialog(place: place, store: agent?.customizations ?? .favourites,
                               title: L(agent != nil ? "agent_project_title" : "favourite_title")))
    }
}

// MARK: - Navn og symbol i sidepanelet

/// Gi et sted i sidepanelet eget navn (alias) og symbol. Mappen på disken endres ikke.
private struct PlaceDialog: View {
    let place: Place
    let store: PlaceCustomizations
    let title: String
    @ViewState private var name = ""
    @ViewState private var icon = ""
    @FocusState private var focused: Bool
    @Environment(Browser.self) private var b

    /// Symbolene man kan velge mellom.
    private static let symbols = [
        "folder.fill", "sparkle", "folder.badge.gearshape", "folder.badge.person.crop", "tray.full.fill", "archivebox.fill",
        "house.fill", "building.2.fill", "briefcase.fill", "doc.fill", "doc.text.fill",
        "book.fill", "books.vertical.fill", "graduationcap.fill", "pencil", "paintbrush.fill",
        "photo.fill", "camera.fill", "film.fill", "music.note", "mic.fill",
        "terminal.fill", "chevron.left.forwardslash.chevron.right", "hammer.fill", "wrench.and.screwdriver.fill", "gearshape.fill",
        "cpu.fill", "server.rack", "externaldrive.fill", "icloud.fill", "network",
        "globe", "cloud.fill", "arrow.down.circle.fill", "shippingbox.fill", "cart.fill",
        "person.fill", "person.2.fill", "heart.fill", "star.fill", "flag.fill",
        "bookmark.fill", "tag.fill", "lock.fill", "key.fill", "bolt.fill",
        "leaf.fill", "flame.fill", "sparkles", "gamecontroller.fill", "airplane",
    ]

    private var standardName: String { place.standardName ?? place.name }
    private var standardIcon: String { place.standardIcon ?? place.icon }

    var body: some View {
        PDialog(title, buttons: [
            DialogButton(text: L("favourite_reset")) {
                name = ""
                icon = standardIcon
            },
            .close(L("cancel")),
            DialogButton(text: L("favourite_save")) { save() },
        ], width: 460) {
            VStack(alignment: .leading, spacing: 10) {
                PField(placeholder: standardName, text: $name, icon: icon, onSubmit: save, focused: $focused)
                Text(L("favourite_name_hint"))
                    .font(.system(size: PF.small))
                    .foregroundStyle(PT.muted)
                    .fixedSize(horizontal: false, vertical: true)
                Text(L("favourite_icon"))
                    .font(.system(size: PF.small, weight: .bold))
                    .foregroundStyle(PT.topBarText)
                    .padding(.top, 6)
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(34), spacing: 6), count: 10), spacing: 6) {
                    ForEach(symbolChoices, id: \.self) { s in
                        let active = s == icon
                        Image(systemName: s)
                            .font(.system(size: 15))
                            .foregroundStyle(active ? PT.navActive : PT.link)
                            .frame(width: 34, height: 34)
                            .background(active ? PT.pressedBg : Color.clear)
                            .pBorder(active ? PT.pressedBorder : PT.border.opacity(0.35))
                            .contentShape(Rectangle())
                            .onTapGesture { icon = s }
                            .help(s)
                    }
                }
            }
            .padding(1)
        }
        .onAppear {
            name = place.name == standardName ? "" : place.name
            icon = place.icon
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { focused = true }
        }
    }

    /// Standardsymbolet til stedet (og et symbol valgt tidligere) står først, så de alltid kan velges.
    private var symbolChoices: [String] {
        var list = Self.symbols
        for s in [place.icon, standardIcon].reversed() where !list.contains(s) { list.insert(s, at: 0) }
        return list
    }

    private func save() {
        store.customize(place, name: name, icon: icon)
        b.ui.dismissDialog()
    }
}

// MARK: - Info

private struct FileInfoDialog: View {
    let item: FileItem
    @Environment(Browser.self) private var b
    @ViewState private var total: (bytes: Int64, files: Int)?

    var body: some View {
        PDialog(item.name, buttons: [
            DialogButton(text: L("menu_copy_path")) { b.copyPaths([item]) },
            DialogButton(text: L("menu_reveal_in_finder")) { b.revealInFinder([item]) },
            .close(),
        ], width: 500) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 14) {
                    FileIcon(item: item, size: 64, thumbnail: true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.name).font(.system(size: PF.title, weight: .semibold)).foregroundStyle(PT.text)
                            .textSelection(.enabled)
                        Text(item.kind).foregroundStyle(PT.muted)
                    }
                }
                PDivider(color: PT.border.opacity(0.5))
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 7) {
                    row(L("info_size"), sizeText)
                    row(L("info_where"), item.url.deletingLastPathComponent().path)
                    if item.isSymlink {
                        row(L("info_target"), (try? FileManager.default.destinationOfSymbolicLink(atPath: item.path)) ?? "–")
                    }
                    row(L("info_created"), formatDate(item.created))
                    row(L("info_modified"), formatDate(item.modified))
                    row(L("info_permissions"), permissionsText(item.path))
                    row(L("info_hidden"), item.isHidden ? L("yes") : L("no"))
                }
            }
        }
        .task {
            guard item.isFolder || item.isPackage else { return }
            let url = item.url
            async let result = Task.detached(priority: .utility) { directorySize(url) }.value
            total = await result
        }
    }

    private var sizeText: String {
        if let s = item.size { return "\(formatBytes(s)) (\(s.formatted()) " + L("bytes") + ")" }
        guard let total else { return L("info_counting") }
        return formatBytes(total.bytes) + "  ·  " + Lp("info_files", total.files)
    }

    private func row(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(PT.muted).gridColumnAlignment(.trailing)
            Text(value).foregroundStyle(PT.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Åpne med

/// Programmene som kan åpne filen, med standardprogrammet først.
struct OpenWithDialog: View {
    let items: [FileItem]
    @Environment(Browser.self) private var b

    var body: some View {
        let first = items.first?.url
        let standard = first.flatMap { NSWorkspace.shared.urlForApplication(toOpen: $0) }
        let apps = first.map { NSWorkspace.shared.urlsForApplications(toOpen: $0) } ?? []
        let ordered = (standard.map { [$0] } ?? []) + apps.filter { $0 != standard }
        PDialog(L("menu_open_with"), buttons: [.close(L("cancel"))]) {
            VStack(spacing: 4) {
                if ordered.isEmpty {
                    Text(L("open_with_none")).foregroundStyle(PT.muted)
                }
                ForEach(ordered, id: \.self) { app in
                    AppRow(app: app, isDefault: app == standard) {
                        b.ui.dismissDialog()
                        b.open(items, with: app)
                    }
                }
            }
        }
    }

    private struct AppRow: View {
        let app: URL
        let isDefault: Bool
        let action: () -> Void
        @ViewState private var hover = false

        var body: some View {
            HStack(spacing: 10) {
                Image(nsImage: IconCache.icon(app.path)).resizable().frame(width: 24, height: 24)
                Text(FileManager.default.displayName(atPath: app.path)).foregroundStyle(PT.text)
                if isDefault { Text(L("open_with_default")).foregroundStyle(PT.muted) }
                Spacer()
            }
            .padding(6)
            .background(hover ? PT.pressedBg : Color.clear)
            .pBorder(hover ? PT.pressedBorder : Color.clear)
            .contentShape(Rectangle())
            .onHover { hover = $0 }
            .onTapGesture(perform: action)
        }
    }
}

// MARK: - Hurtigtaster

/// Oversikt over alle hurtigtastene, gruppert. Åpnes med ?-knappen øverst eller ⌘?.
struct ShortcutsDialog: View {
    private typealias Row = (keys: String, text: String)

    private var sections: [(title: String, rows: [Row])] {
        [
            (L("sc_section_general"), [
                ("⌘N", L("menu_new_window")),
                ("⌘1 / ⌘2 / ⌘3", L("menu_as_list") + " / " + L("menu_as_icons") + " / " + L("menu_dual")),
                ("⌘F", L("menu_filter")),
                ("⌘L", L("menu_go_to_address")),
                ("⌘R", L("menu_refresh")),
                ("⇧⌘.", L("menu_toggle_hidden")),
                ("⌥⌘S", L("menu_toggle_sidebar")),
                ("⌥⌘I", L("menu_toggle_monitor")),
                ("⌘Z / ⇧⌘Z", L("sc_undo")),
                ("⇥ / ⇧⇥", L("sc_tab_areas")),
                ("⌘?", L("menu_shortcuts")),
            ]),
            (L("sc_section_navigate"), [
                ("⌘[ / ⌘]", L("back") + " / " + L("forward")),
                ("⌘↑", L("up")),
                ("⇧⌘H", L("place_home")),
                ("⇧⌘D", L("place_desktop")),
                ("⇧⌘O", L("place_documents")),
                ("⌥⌘L", L("place_downloads")),
                ("⇧⌘A", L("place_applications")),
            ]),
            (L("sc_section_files"), [
                ("↩", L("sc_open_enter")),
                ("⌘↓ / ⌘O", L("menu_open")),
                ("⌘↩", L("menu_rename")),
                ("Space / ⌘Y", L("menu_quick_look")),
                ("⌘I", L("menu_get_info")),
                ("⌘D", L("menu_duplicate")),
                ("⇧⌘N", L("menu_new_folder")),
                ("⌘C / ⌘V", L("sc_copy_paste")),
                ("⌥⌘V", L("menu_move_here")),
                ("⌥⌘C", L("menu_copy_path")),
                ("⇧⌘R", L("menu_reveal_in_finder")),
                ("⌥⌘T", L("menu_open_in_terminal")),
                ("⌥⌘K", L("sc_open_agent", AgentSettings.shared.active?.name ?? L("agent_generic"))),
                ("⌘⌫ / ⌦", L("menu_trash")),
                ("⇧⌦", L("sc_delete_forever")),
                ("⇧⌘⌫", L("menu_empty_trash")),
            ]),
            (L("sc_section_list"), [
                ("↑ ↓ ← →", L("sc_move_selection")),
                ("⇧ + ↑ ↓", L("sc_extend_selection")),
                ("Home / End", L("sc_first_last")),
                ("⌘A", L("sc_select_all")),
                ("a–z", L("sc_type_select")),
                ("esc", L("sc_clear")),
                ("⌘R", L("sc_show_in_folder")),
            ]),
            (L("sc_section_dual"), [
                ("⇥ / ⇧⇥", L("sc_dual_tab")),
                ("F5 / ⇧⌘C", L("dual_copy_to_other")),
                ("F6 / ⇧⌘M", L("dual_move_to_other")),
                ("⌥⌘← / ⌥⌘→", L("dual_show_left") + " / " + L("dual_show_right")),
                ("⌥⌘U", L("dual_swap")),
                ("→ / ←", L("sc_tree_arrows")),
                ("⌘↑", L("sc_tree_up")),
                (L("sc_drag"), L("sc_drag_copy")),
            ]),
            (L("sc_section_sidebar"), [
                ("↑ ↓", L("sc_sidebar_arrows")),
                ("↩ / →", L("sc_sidebar_to_list")),
            ]),
            (L("sc_section_address"), [
                ("↩", L("sc_address_go")),
                ("⇥", L("sc_address_complete_tab")),
                ("esc", L("sc_address_cancel")),
            ]),
        ]
    }

    var body: some View {
        PDialog(L("menu_shortcuts"), buttons: [.close()], width: 560) {
            VStack(alignment: .leading, spacing: 18) {
                ForEach(sections, id: \.title) { section in
                    VStack(alignment: .leading, spacing: 0) {
                        Text(section.title)
                            .font(.system(size: PF.body, weight: .bold))
                            .foregroundStyle(PT.topBarText)
                            .padding(.bottom, 6)
                        ForEach(Array(section.rows.enumerated()), id: \.offset) { i, row in
                            HStack(alignment: .firstTextBaseline, spacing: 12) {
                                Text(row.keys)
                                    .font(.system(size: PF.body, weight: .semibold).monospaced())
                                    .foregroundStyle(PT.link)
                                    .frame(width: 170, alignment: .leading)
                                Text(row.text)
                                    .foregroundStyle(PT.text)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(.vertical, 5)
                            .padding(.horizontal, 6)
                            .background(i.isMultiple(of: 2) ? PT.border.opacity(0.08) : Color.clear)
                        }
                    }
                }
                Text(L("sc_fn_note"))
                    .font(.system(size: PF.small))
                    .foregroundStyle(PT.muted)
            }
        }
    }
}
