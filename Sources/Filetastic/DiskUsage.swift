import SwiftUI

/// Hvor mye plass mappene i fillisten bruker, som en stolpe delt i mappene. Bare mappene som vises (filteret og
/// «vis skjulte filer» gjelder). Størrelsene telles i bakgrunnen, og diagrammet fylles ut etter hvert.
/// Klikk på en mappe i listen for å åpne den.
struct DiskUsageDialog: View {
    @Environment(Browser.self) private var b
    /// Mappene som telles, i rekkefølgen fra fillisten (fryses når dialogen åpnes).
    @ViewState private var folders: [FileItem] = []
    @ViewState private var sizes: [String: Int64] = [:]
    /// Filene rett i mappen (ikke i undermappene), som får én felles bit.
    @ViewState private var files: (count: Int, bytes: Int64) = (0, 0)
    @ViewState private var hovered: String?
    /// Mapper med byggefiler som ble funnet under tellingen (se [BuildDirs]), og dem brukeren har tatt bort krysset for.
    @ViewState private var builds: [BuildDir] = []
    @ViewState private var unchecked: Set<String> = []
    @Environment(\.dialogContentHeight) private var contentHeight

    /// Så mange mapper får egen bit; resten slås sammen til «Andre».
    private static let maxSlices = 10
    private static let othersID = "\u{0}others"
    private static let filesID = "\u{0}files"

    private struct Slice: Identifiable {
        let id: String
        let name: String
        let bytes: Int64
        let color: Color
    }

    var body: some View {
        PDialog(L("usage_title", FileManager.default.displayName(atPath: b.url.path)), buttons: [.close()], width: 560) {
            VStack(alignment: .leading, spacing: 14) {
                if folders.isEmpty && files.count == 0 {
                    Text(L("usage_no_folders") + (b.showHidden ? "" : " *")).foregroundStyle(PT.muted)
                } else {
                    content
                }
                // Skjulte filer og mapper telles ikke, verken her eller i undermappene.
                if !b.showHidden {
                    Text("* " + L("usage_hidden_excluded"))
                        .font(.system(size: PF.small))
                        .foregroundStyle(PT.muted)
                }
            }
        }
        // Telles på nytt når «vis skjulte filer» slås av eller på mens dialogen er åpen.
        .task(id: b.showHidden) { await count() }
    }

    @ViewBuilder private var content: some View {
        let slices = self.slices
        let total = slices.reduce(Int64(0)) { $0 + $1.bytes }
        let done = sizes.count == folders.count
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                if let h = slices.first(where: { $0.id == hovered }) {
                    // Mappen musen er over, i stolpen eller listen
                    Text(h.name).bold().foregroundStyle(PT.text).lineLimit(1).truncationMode(.middle)
                    Text(formatBytes(h.bytes)).foregroundStyle(PT.text)
                    Text(percent(h.bytes, of: total)).foregroundStyle(PT.muted)
                } else {
                    if !done { Spinner(size: 13) }
                    Text((done
                         ? L("usage_total", formatBytes(total), contents)
                         : L("usage_progress", sizes.count, folders.count, formatBytes(total)))
                        + (b.showHidden ? "" : " *"))
                        .foregroundStyle(PT.muted)
                }
            }
            .frame(height: 18)
            if total > 0 {
                bar(slices, total: total)
                    .animation(.easeOut(duration: 0.15), value: hovered)

                PDivider(color: PT.border.opacity(0.5))
                legend(slices, total: total)
            }
            if !builds.isEmpty {
                cleanup
                    .padding(12)
                    .background(PT.topBar.opacity(0.35))
                    .pBorder(PT.border.opacity(0.5))
            }
        }
    }

    // MARK: Byggefiler

    private var checked: [BuildDir] { builds.filter { !unchecked.contains($0.id) } }

    /// Mappene med byggefiler, størst først, med kryss for dem som skal flyttes til papirkurven.
    private var cleanup: some View {
        let selected = checked
        let base = b.url.standardizedFileURL.path
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L("clean_title")).bold().foregroundStyle(PT.text)
                Spacer()
                Text(formatBytes(builds.reduce(Int64(0)) { $0 + $1.bytes })).foregroundStyle(PT.muted).monospacedDigit()
            }
            Text(L("clean_help"))
                .font(.system(size: PF.small))
                .foregroundStyle(PT.muted)
                .fixedSize(horizontal: false, vertical: true)
            AutoHeightScroll(maxHeight: max(112, contentHeight * 0.3)) {
                VStack(spacing: 2) {
                    ForEach(builds) { d in
                        let on = !unchecked.contains(d.id)
                        HStack(spacing: 8) {
                            Image(systemName: on ? "checkmark.square.fill" : "square")
                                .foregroundStyle(on ? PT.link : PT.muted)
                            Text(d.path.hasPrefix(base + "/") ? String(d.path.dropFirst(base.count + 1)) : d.path)
                                .foregroundStyle(PT.text)
                                .lineLimit(1)
                                .truncationMode(.head)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Text(d.kind.label).foregroundStyle(PT.muted).lineLimit(1)
                            Text(formatBytes(d.bytes))
                                .foregroundStyle(PT.text)
                                .monospacedDigit()
                                .frame(width: 80, alignment: .trailing)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            if on { unchecked.insert(d.id) } else { unchecked.remove(d.id) }
                        }
                        .help(d.path)
                        .accessibilityAddTraits(on ? [.isSelected, .isButton] : .isButton)
                    }
                }
            }
            PButton(text: L("clean_trash", formatBytes(selected.reduce(Int64(0)) { $0 + $1.bytes })), icon: "trash",
                    enabled: !selected.isEmpty) {
                trashBuilds(selected)
            }
        }
    }

    /// Flytter mappene til papirkurven (kan angres med ⌘Z) og trekker dem fra i diagrammet.
    private func trashBuilds(_ list: [BuildDir]) {
        b.trash(urls: list.map(\.url))
        let gone = Set(list.filter { !FileManager.default.fileExists(atPath: $0.path) }.map(\.id))
        for d in list where gone.contains(d.id) {
            if d.path == d.top {
                folders.removeAll { $0.path == d.top }
                sizes[d.top] = nil
            } else if d.inPie, let s = sizes[d.top] {
                sizes[d.top] = max(0, s - d.bytes)
            }
        }
        builds.removeAll { gone.contains($0.id) }
    }

    /// Stolpen: én bit per mappe, bredden etter størrelsen, i samme farger som listen under. Linjen over stolpen
    /// viser mappen musen er over; et klikk åpner mappen.
    private func bar(_ slices: [Slice], total: Int64) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { geo in
                // Små biter får minst 3 punkter, så de kan sees og pekes på
                let gaps = CGFloat(max(slices.count - 1, 0))
                let width = max(geo.size.width - gaps, 0)
                HStack(spacing: 1) {
                    ForEach(slices) { s in
                        let active = hovered == s.id
                        Rectangle()
                            .fill(s.color)
                            .opacity(hovered == nil || active ? 1 : 0.45)
                            .frame(width: max(3, width * CGFloat(Double(s.bytes) / Double(total))))
                            .frame(maxHeight: .infinity)
                            .scaleEffect(y: active ? 1 : 0.8)
                            .contentShape(Rectangle())
                            .onHover { inside in
                                if inside { hovered = s.id } else if hovered == s.id { hovered = nil }
                            }
                            .onTapGesture {
                                guard let folder = folders.first(where: { $0.path == s.id }) else { return }
                                b.ui.dismissDialog()
                                b.go(folder.url)
                            }
                    }
                }
                .frame(width: geo.size.width, alignment: .leading)
                .clipped()
            }
            .frame(height: 34)
        }
    }

    private func legend(_ slices: [Slice], total: Int64) -> some View {
        VStack(spacing: 2) {
            ForEach(slices) { s in
                let folder = folders.first { $0.path == s.id }
                HStack(spacing: 10) {
                    RoundedRectangle(cornerRadius: 2).fill(s.color).frame(width: 12, height: 12)
                    Text(s.name)
                        .foregroundStyle(PT.text)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(formatBytes(s.bytes)).foregroundStyle(PT.text).monospacedDigit()
                    Text(percent(s.bytes, of: total))
                        .foregroundStyle(PT.muted)
                        .monospacedDigit()
                        .frame(width: 52, alignment: .trailing)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(hovered == s.id ? PT.pressedBg : Color.clear)
                .contentShape(Rectangle())
                .onHover { inside in
                    if inside { hovered = s.id } else if hovered == s.id { hovered = nil }
                }
                .onTapGesture {
                    guard let folder else { return }
                    b.ui.dismissDialog()
                    b.go(folder.url)
                }
                .help(folder.map { L("usage_open", $0.name) } ?? "")
            }
        }
    }

    /// «36 mapper og 12 filer» (eller bare den ene delen).
    private var contents: String {
        let parts = [
            folders.isEmpty ? nil : Lp("usage_folders", folders.count),
            files.count == 0 ? nil : Lp("info_files", files.count),
        ].compactMap { $0 }
        return parts.count == 2 ? L("usage_and", parts[0], parts[1]) : parts.first ?? ""
    }

    /// Bitene i diagrammet: de største mappene, størst først, og resten samlet. Filene rett i mappen er
    /// alltid én egen bit (sortert inn etter størrelse). Mapper som er tomme eller ikke ferdig talt, er ikke med.
    private var slices: [Slice] {
        var counted: [(id: String, name: String, bytes: Int64)] = []
        for f in folders {
            if let bytes = sizes[f.path], bytes > 0 { counted.append((f.path, f.name, bytes)) }
        }
        counted.sort { a, b in
            if a.bytes != b.bytes { return a.bytes > b.bytes }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
        var top = counted.count > Self.maxSlices + 1 ? Array(counted.prefix(Self.maxSlices)) : counted
        let rest = counted.dropFirst(top.count)
        if files.bytes > 0 {
            let i = top.firstIndex { $0.bytes < files.bytes } ?? top.endIndex
            top.insert((Self.filesID, Lp("usage_loose_files", files.count), files.bytes), at: i)
        }
        var list = top.enumerated().map { i, p in
            Slice(id: p.id, name: p.name, bytes: p.bytes, color: Self.color(i))
        }
        if !rest.isEmpty {
            list.append(Slice(
                id: Self.othersID,
                name: L("usage_others", rest.count),
                bytes: rest.reduce(Int64(0)) { $0 + $1.bytes },
                color: PT.muted
            ))
        }
        return list
    }

    /// Godt adskilte farger rundt fargehjulet (gyldent snitt), så nabobitene ikke ligner.
    private static func color(_ i: Int) -> Color {
        let hue = (0.58 + Double(i) * 0.381966).truncatingRemainder(dividingBy: 1)
        return Color(hue: hue, saturation: 0.62, brightness: 0.86)
    }

    private func percent(_ part: Int64, of total: Int64) -> String {
        guard total > 0 else { return "–" }
        return (Double(part) / Double(total)).formatted(.percent.precision(.fractionLength(1)).locale(Lang.locale))
    }

    /// Teller mappene, noen om gangen, og viser hver størrelse så snart den er klar.
    /// Avbrytes når dialogen lukkes.
    private func count() async {
        let list = b.visible.filter { $0.isFolder || $0.isPackage }
        let skipHidden = !b.showHidden
        folders = list
        sizes = [:]
        builds = []
        // Inni en mappe med byggefiler (som node_modules) er alt byggefiler; da tilbys ingen rydding.
        let inside = BuildDirs.isInside(b.url)
        let root = b.url.standardizedFileURL
        let loose = b.visible.filter { !$0.isFolder && !$0.isPackage }
        files = (loose.count, loose.reduce(Int64(0)) { $0 + ($1.size ?? 0) })
        if !inside && skipHidden {
            // Skjulte byggemapper rett i mappen (som .build ved Package.swift) vises ikke i diagrammet
            let found = await Task.detached(priority: .utility) { BuildDirs.hidden(in: root, top: root.path) }.value
            add(found)
        }
        await withTaskGroup(of: (String, BuildDirs.Scan).self) { group in
            var pending = list.makeIterator()
            func addNext() {
                guard let f = pending.next() else { return }
                let url = f.url, path = f.path
                group.addTask(priority: .utility) { (path, BuildDirs.scan(url, skipHidden: skipHidden, find: !inside)) }
            }
            for _ in 0..<4 { addNext() }
            for await (path, scan) in group {
                sizes[path] = scan.bytes
                add(scan.builds)
                addNext()
            }
        }
    }

    private func add(_ found: [BuildDir]) {
        guard !found.isEmpty else { return }
        builds = (builds + found).sorted { $0.bytes != $1.bytes ? $0.bytes > $1.bytes : $0.path < $1.path }
    }
}

// MARK: - Byggefiler

/// Hva slags byggefiler en mappe har. Hver type kjennes igjen på mappenavnet og en fil ved siden av mappen
/// (som package.json ved node_modules), så en mappe som bare heter «build» eller «target» aldri tas med.
enum BuildKind: Sendable {
    case npm, next, swiftpm, cargo, maven, gradle, flutter, xcode

    var label: String {
        switch self {
        case .npm: "npm"
        case .next: "Next.js"
        case .swiftpm: "Swift"
        case .cargo: "Rust"
        case .maven: "Maven"
        case .gradle: "Gradle"
        case .flutter: "Flutter"
        case .xcode: "Xcode"
        }
    }
}

/// En mappe med byggefiler som kan lages på nytt.
struct BuildDir: Identifiable, Sendable {
    let url: URL
    let kind: BuildKind
    let bytes: Int64
    /// Mappen i diagrammet den ligger i (eller er).
    let top: String
    /// Om størrelsen er med i diagrammet (skjulte mapper er ikke det når skjulte filer ikke vises).
    let inPie: Bool

    var path: String { url.path }
    var id: String { path }
}

enum BuildDirs {
    struct Scan: Sendable {
        var bytes: Int64 = 0
        var builds: [BuildDir] = []
    }

    /// Navnene på byggemappene, med filene som må ligge ved siden av.
    private static let rules: [String: [(marker: String, kind: BuildKind)]] = [
        "node_modules": [("package.json", .npm)],
        ".next": [("package.json", .next)],
        ".build": [("Package.swift", .swiftpm)],
        "target": [("Cargo.toml", .cargo), ("pom.xml", .maven)],
        "build": [("build.gradle", .gradle), ("build.gradle.kts", .gradle), ("pubspec.yaml", .flutter)],
        ".gradle": [("build.gradle", .gradle), ("build.gradle.kts", .gradle), ("settings.gradle", .gradle), ("settings.gradle.kts", .gradle)],
        ".dart_tool": [("pubspec.yaml", .flutter)],
    ]

    /// Skjulte byggemapper, og filene som avslører dem.
    private static let hiddenByMarker: [String: [String]] = [
        "package.json": [".next"],
        "Package.swift": [".build"],
        "build.gradle": [".gradle"], "build.gradle.kts": [".gradle"],
        "settings.gradle": [".gradle"], "settings.gradle.kts": [".gradle"],
        "pubspec.yaml": [".dart_tool"],
    ]

    /// Typen byggefiler [dir] har, eller nil når den ikke er en byggemappe.
    nonisolated static func kind(of dir: URL) -> BuildKind? {
        let name = dir.lastPathComponent
        let parent = dir.deletingLastPathComponent()
        if name == "DerivedData", parent.path.hasSuffix("/Library/Developer/Xcode") { return .xcode }
        guard let candidates = rules[name] else { return nil }
        let fm = FileManager.default
        return candidates.first { fm.fileExists(atPath: parent.appendingPathComponent($0.marker).path) }?.kind
    }

    /// Om [url] er en byggemappe eller ligger inni en.
    nonisolated static func isInside(_ url: URL) -> Bool {
        var u = url.standardizedFileURL
        while u.path != "/" {
            if kind(of: u) != nil { return true }
            u = u.deletingLastPathComponent()
        }
        return false
    }

    /// Skjulte byggemapper rett i [dir].
    nonisolated static func hidden(in dir: URL, top: String) -> [BuildDir] {
        Set(hiddenByMarker.values.joined()).compactMap { name in
            let u = dir.appendingPathComponent(name)
            guard let k = kind(of: u) else { return nil }
            return BuildDir(url: u, kind: k, bytes: directorySize(u).bytes, top: top, inPie: false)
        }
    }

    /// Størrelsen på [url] (som directorySize) og byggemappene i den. Byggemappene telles med alt innhold,
    /// og det letes ikke etter flere inni dem. Med [find] usann letes det ikke i det hele tatt.
    nonisolated static func scan(_ url: URL, skipHidden: Bool, find: Bool) -> Scan {
        guard find else { return Scan(bytes: directorySize(url, skipHidden: skipHidden).bytes) }
        let top = url.standardizedFileURL.path
        if let k = kind(of: url) {
            let bytes = directorySize(url).bytes
            return Scan(bytes: bytes, builds: [BuildDir(url: url, kind: k, bytes: bytes, top: top, inPie: true)])
        }
        var result = Scan()
        let keys: [URLResourceKey] = [.fileSizeKey, .isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey]
        let options: FileManager.DirectoryEnumerationOptions = skipHidden ? [.skipsHiddenFiles] : []
        guard let en = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys, options: options, errorHandler: { _, _ in true })
        else { return result }
        for case let u as URL in en {
            if Task.isCancelled { break }
            let v = try? u.resourceValues(forKeys: Set(keys))
            if v?.isRegularFile == true {
                result.bytes += Int64(v?.fileSize ?? 0)
                if skipHidden, hiddenByMarker[u.lastPathComponent] != nil {
                    result.builds += hidden(in: u.deletingLastPathComponent(), top: top)
                        .filter { d in !result.builds.contains { $0.id == d.id } }
                }
            } else if v?.isDirectory == true, v?.isSymbolicLink != true, let k = kind(of: u) {
                en.skipDescendants()
                let bytes = directorySize(u).bytes
                result.bytes += bytes
                result.builds.append(BuildDir(url: u, kind: k, bytes: bytes, top: top, inPie: true))
            }
        }
        return result
    }
}
