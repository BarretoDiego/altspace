// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import AppKit

// MARK: - Catalog

/// One installed `.app` as the Launchpad shows it.
struct LaunchpadApp: Identifiable, Equatable {
    let bundleID: String
    /// `CFBundleDisplayName` → `CFBundleName` → the file name.
    let name: String
    let url: URL
    /// `LSUIElement` / `LSBackgroundOnly`: a menu-bar helper or a background service.
    let isAgent: Bool
    /// Raw `LSApplicationCategoryType` ("public.app-category.games"), read during the scan so the
    /// Category arrangement never opens a bundle on the main thread.
    var category: String? = nil

    var id: String { bundleID }
}

/// Finds the installed applications. Filesystem only — no LaunchServices launch, no network.
///
/// The scan is recursive to three levels so `/Applications/Adobe X/Creative Cloud/*.app` and
/// `/System/Applications/Utilities/*.app` are found, but it never descends into a bundle: an
/// `.app` tree contains helper apps that the person never launched themselves.
enum LaunchpadCatalog {
    static let maxDepth = 3

    static var roots: [URL] {
        [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Applications/Utilities", isDirectory: true),
            FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Applications", isDirectory: true),
        ]
    }

    /// Blocking; call from a background queue. Deduplicated by `CFBundleIdentifier`, first root wins
    /// (`/Applications` beats a copy in `~/Applications`), then sorted like Finder.
    static func scan() -> [LaunchpadApp] {
        let fm = FileManager.default
        var found: [String: LaunchpadApp] = [:]
        for root in roots {
            walk(root, depth: 0, fm: fm, found: &found)
        }
        return found.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private static func walk(_ directory: URL, depth: Int, fm: FileManager, found: inout [String: LaunchpadApp]) {
        guard depth <= maxDepth else { return }
        guard let entries = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        for entry in entries {
            if entry.pathExtension.lowercased() == "app" {
                if let app = readApp(at: entry) { found[app.bundleID] = found[app.bundleID] ?? app }
                continue
            }
            guard depth < maxDepth else { continue }
            guard (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
            walk(entry, depth: depth + 1, fm: fm, found: &found)
        }
    }

    private static func readApp(at url: URL) -> LaunchpadApp? {
        guard let bundle = Bundle(url: url),
              let identifier = bundle.bundleIdentifier,
              !identifier.isEmpty else { return nil }
        let info = bundle.localizedInfoDictionary?.merging(bundle.infoDictionary ?? [:]) { localized, _ in localized }
            ?? bundle.infoDictionary ?? [:]
        let display = (info["CFBundleDisplayName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let bundleName = (info["CFBundleName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let file = url.deletingPathExtension().lastPathComponent
        let name = [display, bundleName].compactMap { $0 }.first { !$0.isEmpty } ?? file
        let agent = isTrue(info["LSUIElement"]) || isTrue(info["LSBackgroundOnly"])
        let category = (bundle.infoDictionary?["LSApplicationCategoryType"] as? String)
            ?? (info["LSApplicationCategoryType"] as? String)
        return LaunchpadApp(bundleID: identifier, name: name, url: url, isAgent: agent, category: category)
    }

    /// `LSUIElement` is a bool in a modern plist and "1"/"YES" in older ones.
    static func isTrue(_ value: Any?) -> Bool {
        switch value {
        case let flag as Bool: return flag
        case let number as NSNumber: return number.boolValue
        case let text as String:
            return ["1", "yes", "true"].contains(text.trimmingCharacters(in: .whitespaces).lowercased())
        default: return false
        }
    }
}

// MARK: - Icons

/// App icons, rasterised once per bundle on a background queue at the size the grid draws them.
///
/// `NSWorkspace.icon(forFile:)` hands back a lazy multi-resolution image whose first draw decodes
/// an `.icns` on the main thread; with ~200 apps that was a visible hitch on the first open. Here
/// each icon is drawn once into a bitmap of exactly the pixels a cell needs, off the main thread,
/// and the grid only ever blits it. A cell whose icon is not ready yet draws a placeholder tile.
enum LaunchpadIcons {
    private static let lock = NSLock()
    private static var cache: [String: NSImage] = [:]
    private static var cachedPixels = 0
    private static let queue = DispatchQueue(label: "altspace.launchpad.icons", qos: .userInitiated)

    /// Thread-safe read.
    static func cached(_ bundleID: String) -> NSImage? {
        lock.lock(); defer { lock.unlock() }
        return cache[bundleID]
    }

    /// Rasterises every missing icon (in the given order, so the visible page comes first) and
    /// calls `progress` on the main thread after each batch. A bigger pixel size than the cache
    /// holds drops the cache first: icons are never upscaled.
    static func preload(_ apps: [LaunchpadApp], pixels: Int, progress: @escaping () -> Void) {
        lock.lock()
        if pixels > cachedPixels {
            cache.removeAll()
            cachedPixels = pixels
        }
        let size = cachedPixels
        let missing = apps.filter { cache[$0.bundleID] == nil }
        lock.unlock()
        guard !missing.isEmpty else { return }

        queue.async {
            var batch = 0
            for app in missing {
                if cached(app.bundleID) != nil { continue }
                let image = render(app.url, pixels: size)
                lock.lock(); cache[app.bundleID] = image; lock.unlock()
                batch += 1
                if batch == 24 {
                    batch = 0
                    DispatchQueue.main.async(execute: progress)
                }
            }
            DispatchQueue.main.async(execute: progress)
        }
    }

    /// Blocks until queued rasterisation finished (snapshot harness only).
    static func waitForPending() {
        queue.sync {}
    }

    private static func render(_ url: URL, pixels: Int) -> NSImage {
        let source = NSWorkspace.shared.icon(forFile: url.path)
        let side = max(32, pixels)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                         isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep) else {
            return source
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        source.draw(in: NSRect(x: 0, y: 0, width: side, height: side), from: .zero,
                    operation: .sourceOver, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        // Point size = half the pixels: a 2× bitmap. On a 1× screen it is simply downsampled.
        rep.size = NSSize(width: CGFloat(side) / 2, height: CGFloat(side) / 2)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }
}

// MARK: - Persisted layout

/// One cell of the saved layout. Apps and folders share the list so the order is the layout.
struct LaunchpadItem: Codable, Equatable {
    enum Kind: String, Codable { case app, folder }

    var kind: Kind
    var bundleID: String?
    /// Stable folder identity (apps use their bundle id): survives reordering, so an open folder,
    /// a rename or a drag never follows an index that shifted underneath it.
    var folderID: String?
    var name: String?
    var children: [String]

    /// The id the grid and drag payloads use: the bundle id, or `folder:<id>`.
    var cellID: String {
        kind == .app ? (bundleID ?? "") : "folder:\(folderID ?? "")"
    }

    static func app(_ bundleID: String) -> LaunchpadItem {
        LaunchpadItem(kind: .app, bundleID: bundleID, folderID: nil, name: nil, children: [])
    }

    static func folder(name: String, children: [String], id: String = UUID().uuidString) -> LaunchpadItem {
        LaunchpadItem(kind: .folder, bundleID: nil, folderID: id, name: name, children: children)
    }

    private enum CodingKeys: String, CodingKey { case kind, bundleID, id, name, children }

    init(kind: Kind, bundleID: String?, folderID: String?, name: String?, children: [String]) {
        self.kind = kind
        self.bundleID = bundleID
        self.folderID = folderID
        self.name = name
        self.children = children
    }

    /// Tolerant: an item with no `kind` is read as an app, missing arrays as empty, a folder
    /// without an id (layouts saved before ids existed) gets a fresh one. A file that is not JSON
    /// at all is handled by `LaunchpadStore.load`.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        kind = (try? container.decode(Kind.self, forKey: .kind)) ?? .app
        bundleID = (try? container.decodeIfPresent(String.self, forKey: .bundleID)) ?? nil
        name = (try? container.decodeIfPresent(String.self, forKey: .name)) ?? nil
        children = (try? container.decodeIfPresent([String].self, forKey: .children)) ?? []
        let storedID = (try? container.decodeIfPresent(String.self, forKey: .id)) ?? nil
        folderID = kind == .folder ? (storedID ?? UUID().uuidString) : nil
        if kind == .app, bundleID == nil { throw DecodingError.dataCorruptedError(
            forKey: .bundleID, in: container, debugDescription: "app without bundle id") }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(kind, forKey: .kind)
        switch kind {
        case .app:
            try container.encodeIfPresent(bundleID, forKey: .bundleID)
        case .folder:
            try container.encodeIfPresent(folderID, forKey: .id)
            try container.encode(name ?? "Folder", forKey: .name)
            try container.encode(children, forKey: .children)
        }
    }
}

struct LaunchpadLayout: Codable {
    var version: Int
    var items: [LaunchpadItem]
    var hidden: [String]
    /// "My Groups": named groups of bundle ids, independent of the Manual folders.
    var groups: [LaunchpadGroup]

    static let empty = LaunchpadLayout(version: 1, items: [], hidden: [])

    private enum CodingKeys: String, CodingKey { case version, items, hidden, groups }

    init(version: Int, items: [LaunchpadItem], hidden: [String], groups: [LaunchpadGroup] = []) {
        self.version = version
        self.items = items
        self.hidden = hidden
        self.groups = groups
    }

    /// Item by item: one unreadable entry is skipped instead of discarding the whole layout.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = (try? container.decodeIfPresent(Int.self, forKey: .version)) ?? 1
        hidden = (try? container.decodeIfPresent([String].self, forKey: .hidden)) ?? []
        // Layouts saved before groups existed simply have none.
        groups = LaunchpadGroups.normalized((try? container.decodeIfPresent([LaunchpadGroup].self, forKey: .groups)) ?? [])
        var list: [LaunchpadItem] = []
        if var array = try? container.nestedUnkeyedContainer(forKey: .items) {
            while !array.isAtEnd {
                if let item = try? array.decode(LaunchpadItem.self) {
                    list.append(item)
                } else {
                    _ = try? array.decode(Skip.self)
                }
            }
        }
        items = list
    }

    private struct Skip: Decodable { init(from decoder: Decoder) throws {} }
}

enum LaunchpadStore {
    static var fileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("AltSpace", isDirectory: true)
            .appendingPathComponent("launchpad.json")
    }

    /// A file that is not a layout at all is moved aside (`launchpad.corrupt-<time>.json`) before
    /// the default layout is used, so the next save never overwrites the only copy of the
    /// person's folders. A missing file is simply the first run.
    static func load() -> LaunchpadLayout {
        let url = fileURL
        guard let data = try? Data(contentsOf: url) else { return .empty }
        if let layout = try? JSONDecoder().decode(LaunchpadLayout.self, from: data) {
            return layout
        }
        let stamp = Int(Date().timeIntervalSince1970)
        let backup = url.deletingLastPathComponent().appendingPathComponent("launchpad.corrupt-\(stamp).json")
        do {
            try FileManager.default.moveItem(at: url, to: backup)
            HotkeyLog.write("launchpad: unreadable layout moved to \(backup.lastPathComponent)")
        } catch {
            HotkeyLog.write("launchpad: unreadable layout, backup failed \(error.localizedDescription)")
        }
        return .empty
    }

    static func save(_ layout: LaunchpadLayout) {
        let url = fileURL
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(layout)
            // `.atomic` writes a sibling file and renames it: a crash mid-save never truncates the
            // layout the person arranged.
            try data.write(to: url, options: .atomic)
        } catch {
            HotkeyLog.write("launchpad: save failed \(error.localizedDescription)")
        }
    }
}

// MARK: - Density

/// How tightly the grid packs. Auto follows the screen; the other two shift the icon size and the
/// column cap.
enum LaunchpadDensity: String, CaseIterable, Identifiable {
    case auto, compact, comfortable

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: return String(localized: "Automatic")
        case .compact: return String(localized: "Compact")
        case .comfortable: return String(localized: "Comfortable")
        }
    }

    static let defaultsKey = "modules.launchpad.density"

    static var current: LaunchpadDensity {
        get { UserDefaults.standard.string(forKey: defaultsKey).flatMap(LaunchpadDensity.init) ?? .auto }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: defaultsKey) }
    }
}
