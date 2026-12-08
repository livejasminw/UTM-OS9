import Foundation
import SwiftUI

/// What to start in the emulator.
struct LaunchRequest: Identifiable {
    let id = UUID()
    let title: String
    let rom: URL
    let save: URL
    var card: URL? = nil
}

struct GameEntry: Identifiable, Hashable {
    var id: URL { url }
    let url: URL
    let name: String
    let system: String
}

/// An e-Reader save that holds a program stored from cards, such as a mini-game.
struct ProgramEntry: Identifiable, Hashable {
    var id: URL { url }
    let url: URL
    let title: String
    let fileName: String
}

/// An e-Reader ROM. Cards only work in an e-Reader of their own region.
struct EReaderEntry: Identifiable, Hashable {
    var id: URL { url }
    let url: URL
    let code: String

    static let names: [String: String] = [
        "PSAE": "e-Reader (USA)",
        "PSAP": "e-Reader (Europe)",
        "PSAJ": "Card e-Reader (Japan)",
        "PEAJ": "Card e-Reader+ (Japan)",
    ]

    var name: String {
        Self.names[code] ?? "e-Reader"
    }

    var isJapanese: Bool {
        code.hasSuffix("J")
    }

    var order: Int {
        ["PSAE", "PSAP", "PEAJ", "PSAJ"].firstIndex(of: code) ?? 9
    }
}

struct CardEntry: Identifiable, Hashable {
    var id: URL { url }
    let url: URL
    let name: String
    let size: Int
}

/// Files live in the app's Documents folder, which is visible in the Files app under
/// On My iPhone > Duo Advance. Files dropped there directly are sorted on the next refresh.
@MainActor
final class Library: ObservableObject {
    @Published private(set) var games: [GameEntry] = []
    @Published private(set) var programs: [ProgramEntry] = []
    @Published private(set) var cards: [CardEntry] = []
    @Published private(set) var ereaders: [EReaderEntry] = []
    @Published var message: String?

    var ereaderROM: URL? {
        ereaders.first?.url
    }

    let root: URL
    let romsDir: URL
    let savesDir: URL
    let programsDir: URL
    let cardsDir: URL
    let statesDir: URL
    let systemDir: URL
    let backupsDir: URL

    static let romExtensions: Set<String> = ["gba", "agb", "gb", "gbc", "cgb", "sgb"]
    static let saveExtensions: Set<String> = ["sav", "srm"]
    static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "heic", "heif", "tif", "tiff", "bmp"]

    init() {
        root = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        romsDir = root.appendingPathComponent("Games", isDirectory: true)
        savesDir = root.appendingPathComponent("Saves", isDirectory: true)
        programsDir = savesDir.appendingPathComponent("e-Reader Programs", isDirectory: true)
        cardsDir = root.appendingPathComponent("e-Reader Cards", isDirectory: true)
        statesDir = root.appendingPathComponent("States", isDirectory: true)
        systemDir = root.appendingPathComponent("System", isDirectory: true)
        backupsDir = root.appendingPathComponent("Backups", isDirectory: true)
        for dir in [romsDir, savesDir, programsDir, cardsDir, statesDir, systemDir, backupsDir] {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        Self.openLog(in: systemDir)
        refresh()
    }

    var biosURL: URL? {
        let url = systemDir.appendingPathComponent("gba_bios.bin")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    // MARK: - Scanning

    func refresh() {
        sortLooseFiles()
        let fm = FileManager.default

        var foundGames: [GameEntry] = []
        var foundEReaders: [EReaderEntry] = []
        for url in contents(of: romsDir) where Self.romExtensions.contains(url.pathExtension.lowercased()) {
            let ext = url.pathExtension.lowercased()
            if ext == "gba" || ext == "agb", let code = Self.eReaderCode(url) {
                foundEReaders.append(EReaderEntry(url: url, code: code))
                continue
            }
            let system = (ext == "gba" || ext == "agb") ? "GBA" : (ext == "gb" ? "GB" : "GBC")
            foundGames.append(GameEntry(url: url, name: url.deletingPathExtension().lastPathComponent, system: system))
        }
        games = foundGames.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        // US and European first, then Japanese; one entry per kind if a ROM was added twice
        var seen = Set<String>()
        ereaders = foundEReaders
            .sorted { ($0.order, $0.url.lastPathComponent) < ($1.order, $1.url.lastPathComponent) }
            .filter { seen.insert($0.code).inserted }

        programs = contents(of: programsDir)
            .filter { Self.saveExtensions.contains($0.pathExtension.lowercased()) }
            .map { url in
                let data = (try? Data(contentsOf: url)) ?? Data()
                let title = Self.eReaderProgramTitle(data) ?? url.deletingPathExtension().lastPathComponent
                return ProgramEntry(url: url, title: title, fileName: url.lastPathComponent)
            }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }

        cards = contents(of: cardsDir)
            .filter { $0.pathExtension.lowercased() == "raw" }
            .map { url in
                let size = (try? fm.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
                return CardEntry(url: url, name: url.deletingPathExtension().lastPathComponent, size: size)
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func contents(of dir: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
    }

    /// Files copied straight into Documents with the Files app or Finder get sorted into folders.
    private func sortLooseFiles() {
        for url in contents(of: root) {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue else {
                continue
            }
            _ = try? place(url, move: true)
        }
    }

    // MARK: - Importing

    /// Imports files picked in the Files app or opened with the app. Returns a summary.
    @discardableResult
    func importFiles(_ urls: [URL]) -> String {
        var lines: [String] = []
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer {
                if scoped {
                    url.stopAccessingSecurityScopedResource()
                }
            }
            do {
                lines.append(try place(url, move: false))
            } catch {
                lines.append("\(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
        refresh()
        let summary = lines.joined(separator: "\n")
        message = summary
        return summary
    }

    enum ImportError: LocalizedError {
        case unknownType
        case unreadableCard

        var errorDescription: String? {
            switch self {
            case .unknownType:
                return "not a ROM, save, BIOS, e-Reader card or card image"
            case .unreadableCard:
                return "no dot-code strip could be read. Open it from Scan Card to crop it to the strip."
            }
        }
    }

    /// Puts one file where it belongs and describes what it became.
    private func place(_ url: URL, move: Bool) throws -> String {
        let ext = url.pathExtension.lowercased()
        let name = url.lastPathComponent
        let fm = FileManager.default

        if Self.romExtensions.contains(ext) {
            let dest = romsDir.appendingPathComponent(name)
            try transfer(url, to: dest, move: move)
            if ext == "gba" || ext == "agb", let code = Self.eReaderCode(dest) {
                return "\(name): \(EReaderEntry(url: dest, code: code).name) added"
            }
            return "\(name): game added"
        }

        if Self.saveExtensions.contains(ext) {
            let data = try Data(contentsOf: url)
            if Self.isEReaderSave(data), let title = Self.eReaderProgramTitle(data) {
                try transfer(url, to: programsDir.appendingPathComponent(name), move: move)
                return "\(name): e-Reader program \u{201C}\(title)\u{201D} added"
            }
            // A game's save: it is used by the game with the same file name
            try transfer(url, to: savesDir.appendingPathComponent(url.deletingPathExtension().lastPathComponent + ".sav"), move: move)
            return "\(name): save added"
        }

        if ext == "raw" {
            try transfer(url, to: cardsDir.appendingPathComponent(name), move: move)
            return "\(name): e-Reader card added"
        }

        if ext == "bin" {
            let size = (try? fm.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
            if size == 16384 {
                try transfer(url, to: systemDir.appendingPathComponent("gba_bios.bin"), move: move)
                return "\(name): GBA BIOS added"
            }
            throw ImportError.unknownType
        }

        if Self.imageExtensions.contains(ext) {
            guard let image = UIImage(contentsOfFile: url.path)?.cgImageUp else {
                throw ImportError.unknownType
            }
            let dest = uniqueURL(in: cardsDir, base: url.deletingPathExtension().lastPathComponent, ext: "raw")
            guard CardDecoder.decode(image, to: dest) else {
                throw ImportError.unreadableCard
            }
            if move {
                try? fm.removeItem(at: url)
            }
            return "\(name): card read and added as \(dest.lastPathComponent)"
        }

        throw ImportError.unknownType
    }

    /// Copies or moves a file, keeping a backup of anything it replaces.
    private func transfer(_ src: URL, to dest: URL, move: Bool) throws {
        let fm = FileManager.default
        if src.standardizedFileURL == dest.standardizedFileURL {
            return
        }
        if fm.fileExists(atPath: dest.path) {
            if fm.contentsEqual(atPath: src.path, andPath: dest.path) {
                if move {
                    try? fm.removeItem(at: src)
                }
                return
            }
            let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
            let backup = backupsDir.appendingPathComponent("\(stamp) \(dest.lastPathComponent)")
            try fm.moveItem(at: dest, to: backup)
        }
        if move {
            try fm.moveItem(at: src, to: dest)
        } else {
            try fm.copyItem(at: src, to: dest)
        }
    }

    func uniqueURL(in dir: URL, base: String, ext: String) -> URL {
        var url = dir.appendingPathComponent(base).appendingPathExtension(ext)
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = dir.appendingPathComponent("\(base) \(n)").appendingPathExtension(ext)
            n += 1
        }
        return url
    }

    func delete(_ url: URL) {
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        try? FileManager.default.moveItem(at: url, to: backupsDir.appendingPathComponent("\(stamp) \(url.lastPathComponent)"))
        refresh()
    }

    func rename(_ url: URL, to newName: String) {
        let clean = newName.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "/", with: "-")
        guard !clean.isEmpty else {
            return
        }
        let dest = url.deletingLastPathComponent().appendingPathComponent(clean).appendingPathExtension(url.pathExtension)
        guard !FileManager.default.fileExists(atPath: dest.path) else {
            message = "There is already a file called \(dest.lastPathComponent)."
            return
        }
        try? FileManager.default.moveItem(at: url, to: dest)
        refresh()
    }

    // MARK: - Launching

    func saveURL(forROM rom: URL) -> URL {
        savesDir.appendingPathComponent(rom.deletingPathExtension().lastPathComponent + ".sav")
    }

    func launch(_ game: GameEntry) -> LaunchRequest {
        LaunchRequest(title: game.name, rom: game.url, save: saveURL(forROM: game.url))
    }

    /// Starts an e-Reader (the first one when none is given), optionally with a card in the reader.
    func launchEReader(_ reader: EReaderEntry? = nil, card: URL? = nil) -> LaunchRequest? {
        guard let reader = reader ?? ereaders.first else {
            return nil
        }
        return LaunchRequest(title: reader.name, rom: reader.url, save: saveURL(forROM: reader.url), card: card)
    }

    /// Starts an e-Reader with a save holding a stored program, which it then runs.
    func launch(_ program: ProgramEntry, on reader: EReaderEntry? = nil) -> LaunchRequest? {
        guard let reader = reader ?? ereaders.first else {
            return nil
        }
        return LaunchRequest(title: program.title, rom: reader.url, save: program.url)
    }

    func stateURL(for request: LaunchRequest) -> URL {
        statesDir.appendingPathComponent(request.save.deletingPathExtension().lastPathComponent + ".ss1")
    }

    // MARK: - Diagnostics

    /// Keeps a short log in System/log.txt (visible in the Files app) so problems can be reported.
    private static func openLog(in dir: URL) {
        let url = dir.appendingPathComponent("log.txt")
        if let size = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int, size > 256 * 1024 {
            try? FileManager.default.removeItem(at: url)
        }
        mb_log_open(url.path)
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        duoLog("--- Duo Advance \(version) started \(Date()) ---")
    }

    // MARK: - File formats

    /// e-Reader ROMs have game code PSAE (US), PSAP (Europe), PSAJ (Card e-Reader, Japan)
    /// or PEAJ (Card e-Reader+, Japan) in the header.
    static func eReaderCode(_ url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return nil
        }
        defer {
            try? handle.close()
        }
        guard (try? handle.seek(toOffset: 0xAC)) != nil, let data = try? handle.read(upToCount: 4), data.count == 4,
              let code = String(data: data, encoding: .ascii) else {
            return nil
        }
        return EReaderEntry.names[code] != nil ? code : nil
    }

    static func isEReaderROM(_ url: URL) -> Bool {
        eReaderCode(url) != nil
    }

    /// e-Reader saves are 128 KB flash with a "Card-E Reader" header at 0xD000 or 0xE000.
    static func isEReaderSave(_ data: Data) -> Bool {
        guard data.count >= 0x20000 else {
            return false
        }
        let sig = Data("Card-E Reader".utf8)
        for offset in [0xD000, 0xE000] where data.subdata(in: offset ..< offset + sig.count) == sig {
            return true
        }
        return false
    }

    /// The name of the program stored in an e-Reader save, if it holds one.
    static func eReaderProgramTitle(_ data: Data) -> String? {
        guard isEReaderSave(data) else {
            return nil
        }
        let start = 0x10004
        var bytes: [UInt8] = []
        for i in start ..< min(start + 33, data.count) {
            let b = data[i]
            if b == 0 || b == 0xFF {
                break
            }
            guard b >= 0x20 && b < 0x7F else {
                return nil
            }
            bytes.append(b)
        }
        let title = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespaces)
        return title.count >= 2 ? title : nil
    }
}

extension UIImage {
    /// The image as a CGImage with its orientation applied.
    var cgImageUp: CGImage? {
        if imageOrientation == .up, let cg = cgImage {
            return cg
        }
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: size.width * scale, height: size.height * scale), format: format)
        let drawn = renderer.image { _ in
            draw(in: CGRect(origin: .zero, size: CGSize(width: size.width * scale, height: size.height * scale)))
        }
        return drawn.cgImage
    }
}

/// Writes a line to the console and to System/log.txt.
func duoLog(_ message: String) {
    mb_log(message)
}
