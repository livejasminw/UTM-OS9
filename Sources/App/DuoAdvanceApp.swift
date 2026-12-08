import SwiftUI
import UniformTypeIdentifiers

@main
struct DuoAdvanceApp: App {
    @StateObject private var library = Library()

    var body: some Scene {
        WindowGroup {
            LibraryView()
                .environmentObject(library)
                .preferredColorScheme(.dark)
                .onOpenURL { url in
                    library.importFiles([url])
                }
        }
    }
}

struct LibraryView: View {
    @EnvironmentObject private var library: Library
    @Environment(\.scenePhase) private var scenePhase
    @State private var playing: LaunchRequest?
    @State private var importing = false
    @State private var scanning = false
    @State private var renaming: URL?
    @State private var newName = ""
    @State private var showingHelp = false
    @State private var choosingFor: EReaderItem?

    private static let importTypes: [UTType] = {
        var types: [UTType] = [.data, .image]
        for ext in ["gba", "gb", "gbc", "sav", "raw", "bin"] {
            if let type = UTType(filenameExtension: ext) {
                types.append(type)
            }
        }
        return types
    }()

    var body: some View {
        NavigationStack {
            List {
                ereaderSection
                if !library.cards.isEmpty {
                    cardsSection
                }
                gamesSection
            }
            .navigationTitle("Duo Advance")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        showingHelp = true
                    } label: {
                        Image(systemName: "questionmark.circle")
                    }
                }
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    Button {
                        scanning = true
                    } label: {
                        Image(systemName: "camera.viewfinder")
                    }
                    Button {
                        importing = true
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .refreshable {
                library.refresh()
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: Self.importTypes, allowsMultipleSelection: true) { result in
            if case .success(let urls) = result {
                library.importFiles(urls)
            }
        }
        .fullScreenCover(item: $playing) { request in
            PlayerView(request: request, stateURL: library.stateURL(for: request), biosURL: library.biosURL)
                .environmentObject(library)
        }
        .fullScreenCover(isPresented: $scanning) {
            CardScannerView()
                .environmentObject(library)
        }
        .sheet(isPresented: $showingHelp) {
            HelpView()
        }
        .alert("Rename", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Rename") {
                if let url = renaming {
                    library.rename(url, to: newName)
                }
                renaming = nil
            }
            Button("Cancel", role: .cancel) {
                renaming = nil
            }
        }
        .confirmationDialog("Which e-Reader?", isPresented: Binding(get: { choosingFor != nil }, set: { if !$0 { choosingFor = nil } }),
                            titleVisibility: .visible, presenting: choosingFor) { item in
            ForEach(library.ereaders) { reader in
                Button(reader.name) {
                    choosingFor = nil
                    start(item, on: reader)
                }
            }
            Button("Cancel", role: .cancel) {
                choosingFor = nil
            }
        } message: { item in
            Text("\u{201C}\(item.title)\u{201D} only works in an e-Reader from the same region as the card. Japanese cards made for the e-Reader+ need the Card e-Reader+.")
        }
        .alert("Library", isPresented: Binding(get: { library.message != nil }, set: { if !$0 { library.message = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(library.message ?? "")
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active {
                library.refresh()
            }
        }
        .onAppear(perform: autoplay)
    }

    /// For automated tests: DUO_AUTOPLAY=ereader, program, or a game's name starts it at launch.
    private func autoplay() {
        guard playing == nil, let target = ProcessInfo.processInfo.environment["DUO_AUTOPLAY"] else {
            return
        }
        duoLog("autoplay: \(target)")
        switch target {
        case "ereader":
            playing = library.launchEReader()
        case "ereader-jp":
            playing = library.ereaders.first { $0.isJapanese }.flatMap { library.launchEReader($0) }
        case "program":
            playing = library.programs.first.map { library.launch($0) } ?? nil
        default:
            playing = library.games.first { $0.name == target }.map { library.launch($0) }
        }
        if playing == nil {
            duoLog("autoplay: nothing to start")
        }
    }

    // MARK: Choosing an e-Reader

    enum EReaderItem {
        case card(URL)
        case program(ProgramEntry)

        var title: String {
            switch self {
            case .card(let url):
                return url.deletingPathExtension().lastPathComponent
            case .program(let program):
                return program.title
            }
        }
    }

    /// Opens a card or stored program, asking which e-Reader to use when there is more than one.
    private func open(_ item: EReaderItem) {
        if library.ereaders.isEmpty {
            library.message = "Add your e-Reader ROM first."
        } else if library.ereaders.count == 1 {
            start(item, on: library.ereaders[0])
        } else {
            choosingFor = item
        }
    }

    private func start(_ item: EReaderItem, on reader: EReaderEntry) {
        switch item {
        case .card(let url):
            playing = library.launchEReader(reader, card: url)
        case .program(let program):
            playing = library.launch(program, on: reader)
        }
    }

    // MARK: Sections

    private var ereaderSection: some View {
        Section {
            if !library.ereaders.isEmpty {
                ForEach(library.ereaders) { reader in
                    Button {
                        playing = library.launchEReader(reader)
                    } label: {
                        row(reader.name, detail: "Scan cards and play stored programs", icon: "rectangle.and.text.magnifyingglass")
                    }
                    .contextMenu {
                        deleteButton(reader.url)
                    }
                }
                ForEach(library.programs) { program in
                    Button {
                        open(.program(program))
                    } label: {
                        row(program.title, detail: program.fileName, icon: "gamecontroller")
                    }
                    .contextMenu {
                        renameButton(program.url, current: program.fileName)
                        deleteButton(program.url)
                    }
                    .swipeActions {
                        deleteButton(program.url)
                    }
                }
            } else {
                Text("Add your e-Reader ROM (.gba) to scan cards and play e-Reader programs and saves.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("e-Reader")
        } footer: {
            if library.ereaderROM != nil && library.programs.isEmpty {
                Text("e-Reader saves that hold a stored program (such as a mini-game) show up here when you add them.")
            }
        }
    }

    private var cardsSection: some View {
        Section("e-Reader Cards") {
            ForEach(library.cards) { card in
                Button {
                    open(.card(card.url))
                } label: {
                    row(card.name, detail: "Opens an e-Reader with this card in the reader", icon: "rectangle.on.rectangle")
                }
                .contextMenu {
                    renameButton(card.url, current: card.name)
                    deleteButton(card.url)
                }
                .swipeActions {
                    deleteButton(card.url)
                }
            }
        }
    }

    private var gamesSection: some View {
        Section("Games") {
            if library.games.isEmpty {
                Text("Tap + to add Game Boy, Game Boy Color and Game Boy Advance games and saves, or copy them into On My iPhone \u{203A} Duo Advance in the Files app.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            ForEach(library.games) { game in
                Button {
                    playing = library.launch(game)
                } label: {
                    row(game.name, detail: game.system, icon: game.system == "GBA" ? "gamecontroller.fill" : "gamecontroller")
                }
                .contextMenu {
                    renameButton(game.url, current: game.name)
                    deleteButton(game.url)
                }
                .swipeActions {
                    deleteButton(game.url)
                }
            }
        }
    }

    private func row(_ title: String, detail: String, icon: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .frame(width: 28)
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .foregroundStyle(.primary)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    private func renameButton(_ url: URL, current: String) -> some View {
        Button {
            newName = URL(fileURLWithPath: current).deletingPathExtension().lastPathComponent
            renaming = url
        } label: {
            Label("Rename", systemImage: "pencil")
        }
    }

    private func deleteButton(_ url: URL) -> some View {
        Button(role: .destructive) {
            library.delete(url)
        } label: {
            Label("Remove", systemImage: "trash")
        }
    }
}

struct HelpView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("Adding files") {
                    Text("Tap + and pick ROMs (.gba, .gb, .gbc), saves (.sav), e-Reader cards (.raw) or card scans. You can also copy files into On My iPhone \u{203A} Duo Advance with the Files app; they are sorted when the app opens.")
                    Text("A save is used by the game with the same name: Pokemon.gba uses Pokemon.sav.")
                    Text("Optional: a GBA BIOS named gba_bios.bin. Without one, the built-in BIOS is used.")
                }
                Section("e-Reader") {
                    Text("Add the e-Reader ROM dumped from your cartridge. Saves holding a stored program, such as an e-Reader mini-game, appear in the e-Reader section and open straight into that program.")
                    Text("You can add e-Readers from different regions, such as the US e-Reader and the Japanese Card e-Reader+. Cards only work in an e-Reader of their own region, so you're asked which one to use when you open a card.")
                    Text("To use a card, tap it in e-Reader Cards, or choose Insert e-Reader Card from the in-game menu, then pick Scan Card in the e-Reader.")
                }
                Section("Scanning cards") {
                    Text("Tap the camera button, line the dot strip up inside the yellow box and take the photo. Then fit the box to the strip, including the black blocks at both ends, and tap Read Card.")
                    Text("Good light, a sharp focus and holding the phone close matter, since the dots are tiny. Cards scanned on a flatbed scanner at 1200 dpi read the most reliably: pick them with Choose Photo or Choose File.")
                    Text("Double-strip cards: scan each strip and insert them one after another when the e-Reader asks.")
                }
                Section("Controls") {
                    Text("Slide your finger between buttons freely. Game controllers work too. The \u{2026} button opens the menu with save states, fast forward and reset.")
                }
            }
            .navigationTitle("Help")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
        }
    }
}
