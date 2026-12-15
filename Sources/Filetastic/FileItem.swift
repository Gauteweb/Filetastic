import AppKit
import QuickLookThumbnailing

/// En fil eller mappe i mappen som vises.
struct FileItem: Identifiable, Hashable, Sendable {
    let url: URL
    /// Full sti uten skråstrek til slutt. Brukes som id (også i utvalget).
    let path: String
    let name: String
    /// Mappe man kan gå inn i. Pakker (.app, .bundle …) regnes som filer, som i Finder.
    let isFolder: Bool
    let isPackage: Bool
    /// Navnet begynner med punktum, eller filen er merket som skjult (som ~/Library).
    let isHidden: Bool
    let isSymlink: Bool
    let size: Int64?
    let modified: Date?
    let created: Date?
    let kind: String

    var id: String { path }

    static let keys: Set<URLResourceKey> = [
        .isDirectoryKey, .isPackageKey, .isHiddenKey, .isSymbolicLinkKey, .fileSizeKey,
        .contentModificationDateKey, .creationDateKey, .localizedTypeDescriptionKey,
    ]

    init(url: URL) {
        let v = try? url.resourceValues(forKeys: Self.keys)
        let std = url.standardizedFileURL
        self.url = std
        path = std.path
        name = std.lastPathComponent.isEmpty ? "/" : std.lastPathComponent
        isSymlink = v?.isSymbolicLink ?? false
        var dir = v?.isDirectory ?? false
        var pkg = v?.isPackage ?? false
        // Lenker følges, så en lenke til en mappe (som /tmp) kan åpnes som en mappe
        if isSymlink, let t = try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]) {
            dir = t.isDirectory ?? false
            pkg = t.isPackage ?? false
        }
        isPackage = pkg
        isFolder = dir && !pkg
        isHidden = (v?.isHidden ?? false) || name.hasPrefix(".")
        size = dir ? nil : Int64(v?.fileSize ?? 0)
        modified = v?.contentModificationDate
        created = v?.creationDate
        kind = v?.localizedTypeDescription ?? ""
    }

    init(path: String, name: String, isFolder: Bool, isPackage: Bool, isHidden: Bool, isSymlink: Bool,
         size: Int64?, modified: Date?, created: Date?, kind: String) {
        url = URL(fileURLWithPath: path, isDirectory: isFolder)
        self.path = path
        self.name = name
        self.isFolder = isFolder
        self.isPackage = isPackage
        self.isHidden = isHidden
        self.isSymlink = isSymlink
        self.size = size
        self.modified = modified
        self.created = created
        self.kind = kind
    }

    /// Innholdet i en mappe (også skjulte filer; de filtreres bort i visningen).
    /// En lenke til en mappe (som ~/OneDrive → ~/Library/CloudStorage/…) leses via målet, siden
    /// contentsOfDirectory ikke følger en lenke som er siste ledd i stien. Filene beholder stien gjennom lenken.
    static func list(_ dir: URL) throws -> [FileItem] {
        try FileManager.default
            .contentsOfDirectory(at: dir.resolvingSymlinksInPath(), includingPropertiesForKeys: Array(keys), options: [])
            .map { FileItem(url: dir.appendingPathComponent($0.lastPathComponent)) }
    }
}

/// Et sted i sidepanelet.
struct Place: Identifiable, Hashable {
    let url: URL
    let name: String
    let icon: String
    var ejectable = false
    /// Navnet og symbolet stedet har uten alias (se [PlaceCustomizations]).
    var standardName: String?
    var standardIcon: String?
    var id: String { url.standardizedFileURL.path }

    init(url: URL, name: String, icon: String, ejectable: Bool = false) {
        self.url = url
        self.name = name
        self.icon = icon
        self.ejectable = ejectable
    }

    /// Sidepanelplassen for en favorittmappe: innebygde steder beholder navn og symbol, andre mapper får mappenavnet.
    static func favourite(path: String) -> Place {
        if let p = builtIn.first(where: { $0.id == path }) { return p }
        let u = URL(fileURLWithPath: path)
        return Place(url: u, name: FileManager.default.displayName(atPath: path), icon: "folder.fill")
    }

    /// Standardstedene (standardfavorittene og snarveiene i Gå-menyen).
    static var builtIn: [Place] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        func dir(_ d: FileManager.SearchPathDirectory) -> URL {
            fm.urls(for: d, in: .userDomainMask).first ?? home
        }
        var list: [Place] = [
            Place(url: home, name: NSUserName(), icon: "house.fill"),
            Place(url: dir(.desktopDirectory), name: L("place_desktop"), icon: "menubar.dock.rectangle"),
            Place(url: dir(.documentDirectory), name: L("place_documents"), icon: "doc.fill"),
            Place(url: dir(.downloadsDirectory), name: L("place_downloads"), icon: "arrow.down.circle.fill"),
            Place(url: URL(fileURLWithPath: "/Applications"), name: L("place_applications"), icon: "square.grid.2x2.fill"),
            Place(url: dir(.picturesDirectory), name: L("place_pictures"), icon: "photo.fill"),
            Place(url: dir(.musicDirectory), name: L("place_music"), icon: "music.note"),
            Place(url: dir(.moviesDirectory), name: L("place_movies"), icon: "film.fill"),
        ]
        let icloud = home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")
        if fm.fileExists(atPath: icloud.path) {
            list.append(Place(url: icloud, name: "iCloud Drive", icon: "icloud.fill"))
        }
        return list
    }

    /// Papirkurven, nederst i sidepanelet.
    static var trash: Place {
        let url = FileManager.default.urls(for: .trashDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")
        return Place(url: url, name: L("place_trash"), icon: "trash")
    }

    /// Mappene Claude Code har vært brukt i, sist brukte først. Claude Code fører listen i `~/.claude.json`
    /// («projects»), og øktene ligger i `~/.claude/projects/<sti med - for tegn som ikke er bokstaver/tall>`;
    /// endringstiden på den mappen sier når prosjektet sist ble brukt. Hjemmemappen og mapper som ikke finnes, tas ikke med.
    /// Leser filer, så kall den utenfor hovedtråden.
    nonisolated static func claudeProjects() -> [Place] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        let config = home.appendingPathComponent(".claude.json")
        guard let data = try? Data(contentsOf: config),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let projects = json["projects"] as? [String: Any]
        else { return [] }
        let sessions = home.appendingPathComponent(".claude/projects")
        let homePath = home.standardizedFileURL.path
        var found: [(url: URL, used: Date)] = []
        for path in projects.keys {
            let url = URL(fileURLWithPath: path).standardizedFileURL
            var isDir: ObjCBool = false
            guard url.path != homePath, url.path != "/",
                  fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue
            else { continue }
            let key = String(url.path.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
            let used = (try? fm.attributesOfItem(atPath: sessions.appendingPathComponent(key).path)[.modificationDate] as? Date)
                ?? .distantPast
            found.append((url, used))
        }
        found.sort { $0.used != $1.used ? $0.used > $1.used : $0.url.path < $1.url.path }
        // Mapper med samme navn får navnet på mappen over i parentes.
        let names = found.map { fm.displayName(atPath: $0.url.path) }
        return found.enumerated().map { i, p in
            var name = names[i]
            if names.filter({ $0 == name }).count > 1 {
                name += " (\(fm.displayName(atPath: p.url.deletingLastPathComponent().path)))"
            }
            return Place(url: p.url, name: name, icon: "sparkle")
        }
    }

    /// Diskene som er koblet til (oppstartsdisken først).
    static func volumes() -> [Place] {
        let keys: [URLResourceKey] = [.volumeLocalizedNameKey, .volumeIsEjectableKey, .volumeIsRemovableKey, .volumeIsBrowsableKey, .volumeIsLocalKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        return urls.compactMap { u in
            let v = try? u.resourceValues(forKeys: Set(keys))
            if v?.volumeIsBrowsable == false { return nil }
            let eject = (v?.volumeIsEjectable ?? false) || (v?.volumeIsRemovable ?? false)
            let icon = u.path == "/" ? "internaldrive.fill" : v?.volumeIsLocal == false ? "server.rack" : "externaldrive.fill"
            return Place(url: u, name: v?.volumeLocalizedName ?? u.lastPathComponent, icon: icon, ejectable: eject && u.path != "/")
        }
    }
}

// MARK: - Formatering

private let sizeFormatter: ByteCountFormatter = {
    let f = ByteCountFormatter()
    f.countStyle = .file
    return f
}()

private let dateFormatter: DateFormatter = {
    let f = DateFormatter()
    f.locale = Lang.locale
    f.dateStyle = .medium
    f.timeStyle = .short
    f.doesRelativeDateFormatting = true
    return f
}()

func formatBytes(_ n: Int64) -> String { sizeFormatter.string(fromByteCount: n) }

func formatDate(_ d: Date?) -> String { d.map(dateFormatter.string(from:)) ?? "–" }

func formatSize(_ item: FileItem) -> String { item.size.map(formatBytes) ?? "–" }

/// Rettighetene som i Terminal (rwxr-xr-x) og eieren.
func permissionsText(_ path: String) -> String {
    guard let a = try? FileManager.default.attributesOfItem(atPath: path) else { return "–" }
    let p = (a[.posixPermissions] as? NSNumber)?.intValue ?? 0
    var s = ""
    for shift in [6, 3, 0] {
        let bits = (p >> shift) & 7
        s += (bits & 4 != 0 ? "r" : "-") + (bits & 2 != 0 ? "w" : "-") + (bits & 1 != 0 ? "x" : "-")
    }
    let owner = a[.ownerAccountName] as? String ?? "?"
    let group = a[.groupOwnerAccountName] as? String ?? "?"
    return "\(s)  \(owner):\(group)"
}

/// Total størrelse og antall filer i en mappe (eller pakke). Kan avbrytes.
/// [skipHidden]: hopp over skjulte filer og mapper (med punktum først eller merket skjult, som ~/Library) og alt i dem.
func directorySize(_ url: URL, skipHidden: Bool = false) -> (bytes: Int64, files: Int) {
    let keys: [URLResourceKey] = [.fileSizeKey, .isRegularFileKey]
    let options: FileManager.DirectoryEnumerationOptions = skipHidden ? [.skipsHiddenFiles] : []
    guard let en = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys, options: options, errorHandler: { _, _ in true })
    else { return (0, 0) }
    var total: Int64 = 0
    var count = 0
    for case let u as URL in en {
        if Task.isCancelled { break }
        let v = try? u.resourceValues(forKeys: Set(keys))
        if v?.isRegularFile == true {
            total += Int64(v?.fileSize ?? 0)
            count += 1
        }
    }
    return (total, count)
}

/// Et ledig navn i [dir]: «navn 2.txt», eller «navn kopi.txt», «navn kopi 2.txt» når [copy] er sann.
func uniqueURL(in dir: URL, name: String, copy: Bool) -> URL {
    let fm = FileManager.default
    var candidate = dir.appendingPathComponent(name)
    if !copy && !fm.fileExists(atPath: candidate.path) { return candidate }
    let ext = (name as NSString).pathExtension
    let base = (name as NSString).deletingPathExtension
    let stem = copy ? base + " " + L("copy_suffix") : base
    var n = copy ? 1 : 2
    while true {
        let s = n == 1 ? stem : "\(stem) \(n)"
        candidate = dir.appendingPathComponent(ext.isEmpty ? s : s + "." + ext)
        if !fm.fileExists(atPath: candidate.path) { return candidate }
        n += 1
    }
}

// MARK: - Ikoner

/// Ikonene fra macOS (samme som i Finder), husket per sti.
@MainActor
enum IconCache {
    private static let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 4000
        return c
    }()

    private static let tinted: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 200
        return c
    }()

    /// Ikonet til filen. Mapper i Claude Code-prosjekter (prosjektmappen og alle mappene under den,
    /// se [ClaudeFolders]) blir oransje når [folder] er sann.
    static func icon(_ path: String, folder: Bool = false) -> NSImage {
        if folder && ClaudeFolders.shared.contains(path) {
            if let i = tinted.object(forKey: path as NSString) { return i }
            let i = tint(plainIcon(path), ClaudeFolders.color)
            tinted.setObject(i, forKey: path as NSString)
            return i
        }
        return plainIcon(path)
    }

    private static func plainIcon(_ path: String) -> NSImage {
        if let i = cache.object(forKey: path as NSString) { return i }
        let i = NSWorkspace.shared.icon(forFile: path)
        cache.setObject(i, forKey: path as NSString)
        return i
    }

    /// Farger ikonet med [color], men beholder lyset og skyggene i det (blandingsmodusen «farge»).
    /// Tegnes på nytt for hver størrelse, så det blir skarpt både i listen og som stort symbol.
    private static func tint(_ base: NSImage, _ color: NSColor) -> NSImage {
        NSImage(size: base.size, flipped: false) { rect in
            base.draw(in: rect)
            // Fargen legges over hele flaten, og så klippes resultatet til ikonets form.
            color.setFill()
            rect.fill(using: .color)
            color.withAlphaComponent(0.35).setFill()
            rect.fill(using: .multiply)
            base.draw(in: rect, from: .zero, operation: .destinationIn, fraction: 1)
            return true
        }
    }
}

/// Mappene som er Claude Code-prosjekter, så de og mappene under dem kan vises med oransje mappeikon.
/// Oppdateres av [Browser.reloadClaudeProjects]; visninger som leser [paths] tegnes på nytt når listen endres.
@MainActor @Observable
final class ClaudeFolders {
    static let shared = ClaudeFolders()
    /// Omtrent fargen i Claude-logoen.
    static let color = NSColor(srgbRed: 0xD9 / 255, green: 0x77 / 255, blue: 0x57 / 255, alpha: 1)
    var paths: Set<String> = [] {
        didSet {
            realPaths = Set(paths.map(Self.real))
            realCache.removeAll()
        }
    }
    /// [paths] med lenker fulgt, så en mappe som nås gjennom en lenke (som `~/OneDrive - …` → `~/Library/CloudStorage/…`)
    /// kjennes igjen uansett hvilken av stiene prosjektet er registrert med.
    @ObservationIgnored private var realPaths: Set<String> = []
    @ObservationIgnored private var realCache: [String: String] = [:]

    private nonisolated static func real(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }

    /// Stien med lenker fulgt. Mappen over slås opp én gang, så en mappeliste koster bare ett oppslag.
    private func realPath(_ path: String) -> String {
        let ns = path as NSString
        let parent = ns.deletingLastPathComponent
        if parent.isEmpty || parent == path { return Self.real(path) }
        let realParent: String
        if let c = realCache[parent] {
            realParent = c
        } else {
            if realCache.count > 2000 { realCache.removeAll() }
            realParent = Self.real(parent)
            realCache[parent] = realParent
        }
        return (realParent as NSString).appendingPathComponent(ns.lastPathComponent)
    }

    private static func within(_ path: String, _ set: Set<String>) -> Bool {
        var p = path
        while !p.isEmpty, p != "/" {
            if set.contains(p) { return true }
            p = (p as NSString).deletingLastPathComponent
        }
        return false
    }

    /// Om [path] er et prosjekt eller ligger inni et.
    func contains(_ path: String) -> Bool {
        if paths.isEmpty { return false }
        return Self.within(path, paths) || Self.within(realPath(path), realPaths)
    }

    /// Om [path] er selve prosjektmappen.
    func isProject(_ path: String) -> Bool {
        if paths.isEmpty { return false }
        return paths.contains(path) || realPaths.contains(Self.real(path))
    }
}

/// Miniatyrbilder av bilder, PDF-er, filmer o.l. (det samme som Finder viser).
enum Thumbs {
    nonisolated(unsafe) private static let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 600
        return c
    }()

    static func get(_ item: FileItem, size: CGFloat) async -> NSImage? {
        let key = "\(item.path)|\(Int(size))|\(item.modified?.timeIntervalSince1970 ?? 0)" as NSString
        if let i = cache.object(forKey: key) { return i }
        let req = QLThumbnailGenerator.Request(
            fileAt: item.url, size: CGSize(width: size, height: size),
            scale: NSScreen.main?.backingScaleFactor ?? 2, representationTypes: .thumbnail
        )
        guard let rep = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: req) else { return nil }
        let img = rep.nsImage
        cache.setObject(img, forKey: key)
        return img
    }
}
