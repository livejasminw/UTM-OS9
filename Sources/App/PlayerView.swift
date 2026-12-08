import SwiftUI

struct PlayerView: View {
    @EnvironmentObject private var library: Library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var session: EmulatorSession
    @State private var merger: TouchKeyMerger?
    @State private var showingCards = false
    @State private var showingScanner = false
    /// Remembered between games: the on-screen buttons are hidden.
    @AppStorage("hideTouchControls") private var hideTouchControls = false
    /// Remembered between games: hide the on-screen buttons while a game controller is connected.
    @AppStorage("autoHideWithController") private var autoHideWithController = true

    private var showsControls: Bool {
        !hideTouchControls && !(autoHideWithController && session.controllerConnected)
    }

    init(request: LaunchRequest, stateURL: URL, biosURL: URL?) {
        _session = StateObject(wrappedValue: EmulatorSession(request: request, stateURL: stateURL, biosURL: biosURL))
    }

    var body: some View {
        GeometryReader { geo in
            let landscape = geo.size.width > geo.size.height
            ZStack(alignment: .top) {
                Color.black.ignoresSafeArea()
                if session.failed {
                    failure
                } else if !showsControls {
                    GameScreen(session: session)
                        .aspectRatio(aspect, contentMode: .fit)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .ignoresSafeArea()
                } else if landscape {
                    landscapeLayout(geo.size)
                } else {
                    portraitLayout(geo.size)
                }
                topBar(landscape: landscape)
                if let notice = session.notice {
                    noticeView(notice)
                }
            }
        }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .onAppear {
            let session = self.session
            merger = TouchKeyMerger { session.setTouchKeys($0) }
            session.start()
        }
        .onDisappear {
            session.stop()
        }
        .onChange(of: scenePhase) { phase in
            session.paused = phase != .active
        }
        .onChange(of: showsControls) { shown in
            if !shown {
                // release any button still held down on the hidden pad
                session.setTouchKeys([])
            }
        }
        .sheet(isPresented: $showingCards, onDismiss: {
            if !showingScanner {
                session.paused = false
            }
        }) {
            CardPickerView { url in
                showingCards = false
                session.insertCard(url)
                session.paused = false
            } onScan: {
                showingCards = false
                showingScanner = true
            }
            .environmentObject(library)
        }
        .fullScreenCover(isPresented: $showingScanner, onDismiss: { session.paused = false }) {
            CardScannerView { url in
                showingScanner = false
                session.insertCard(url)
            }
            .environmentObject(library)
        }
    }

    private var aspect: CGFloat {
        session.isGBA ? 240.0 / 160.0 : 160.0 / 144.0
    }

    private func portraitLayout(_ size: CGSize) -> some View {
        VStack(spacing: 0) {
            Spacer().frame(height: 44)
            GameScreen(session: session)
                .aspectRatio(aspect, contentMode: .fit)
                .frame(maxWidth: .infinity)
            ControlPad(part: .full, showsShoulders: session.isGBA) { keys in
                merger?.set(keys, for: .full)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// The game fills the screen; the buttons sit on top of it at the sides, see-through.
    private func landscapeLayout(_ size: CGSize) -> some View {
        let side = min(max(size.width * 0.2, 150), 260)
        return ZStack {
            GameScreen(session: session)
                .aspectRatio(aspect, contentMode: .fit)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ignoresSafeArea()
            HStack(spacing: 0) {
                ControlPad(part: .left, showsShoulders: session.isGBA) { keys in
                    merger?.set(keys, for: .left)
                }
                .frame(width: side)
                Spacer(minLength: 0)
                ControlPad(part: .right, showsShoulders: session.isGBA) { keys in
                    merger?.set(keys, for: .right)
                }
                .frame(width: side)
            }
        }
    }

    /// In landscape only the menu button shows, at the top centre, so the game gets the whole screen.
    @ViewBuilder
    private func topBar(landscape: Bool) -> some View {
        if landscape {
            HStack(spacing: 6) {
                menu
                if session.fastForward {
                    Image(systemName: "forward.fill")
                        .foregroundStyle(.white.opacity(0.7))
                }
            }
        } else {
            HStack {
                menu
                Text(session.request.title)
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.5))
                    .lineLimit(1)
                Spacer()
                if session.fastForward {
                    Image(systemName: "forward.fill")
                        .foregroundStyle(.white.opacity(0.7))
                        .padding(.trailing, 12)
                }
            }
        }
    }

    private var menu: some View {
        Menu {
            if session.isEReader {
                Button {
                    session.paused = true
                    showingCards = true
                } label: {
                    Label("Insert e-Reader Card", systemImage: "rectangle.and.hand.point.up.left")
                }
                Button {
                    session.paused = true
                    showingScanner = true
                } label: {
                    Label("Scan a New Card", systemImage: "camera.viewfinder")
                }
            }
            Button {
                if showsControls {
                    hideTouchControls = true
                } else {
                    hideTouchControls = false
                    if session.controllerConnected {
                        autoHideWithController = false
                    }
                }
            } label: {
                Label(showsControls ? "Hide Controls" : "Show Controls",
                      systemImage: showsControls ? "eye.slash" : "eye")
            }
            Toggle(isOn: $autoHideWithController) {
                Label("Hide Controls With a Game Controller", systemImage: "gamecontroller")
            }
            Button {
                session.fastForward.toggle()
            } label: {
                Label(session.fastForward ? "Normal Speed" : "Fast Forward", systemImage: "forward")
            }
            Button {
                session.saveState()
            } label: {
                Label("Save State", systemImage: "square.and.arrow.down")
            }
            Button {
                session.loadState()
            } label: {
                Label("Load State", systemImage: "square.and.arrow.up")
            }
            Button {
                session.reset()
            } label: {
                Label("Reset", systemImage: "arrow.counterclockwise")
            }
            Button(role: .destructive) {
                dismiss()
            } label: {
                Label("Quit", systemImage: "xmark")
            }
        } label: {
            Image(systemName: "ellipsis.circle.fill")
                .font(.title2)
                .foregroundStyle(.white.opacity(0.7))
                .padding(10)
        }
    }

    private func noticeView(_ text: String) -> some View {
        VStack {
            Spacer()
            Text(text)
                .font(.footnote)
                .multilineTextAlignment(.center)
                .padding(12)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
                .padding(.horizontal, 24)
                .padding(.bottom, 120)
                .onTapGesture {
                    session.notice = nil
                }
        }
        .task(id: text) {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            if session.notice == text {
                session.notice = nil
            }
        }
    }

    private var failure: some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.triangle")
                .font(.largeTitle)
            Text("This file couldn't be started.")
            Text(session.request.rom.lastPathComponent)
                .font(.footnote)
                .foregroundStyle(.secondary)
            Button("Close") {
                dismiss()
            }
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Picks a card from the library to put in the e-Reader.
struct CardPickerView: View {
    @EnvironmentObject private var library: Library
    @Environment(\.dismiss) private var dismiss
    let onPick: (URL) -> Void
    let onScan: () -> Void

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        onScan()
                    } label: {
                        Label("Scan a New Card", systemImage: "camera.viewfinder")
                    }
                }
                Section("Your Cards") {
                    if library.cards.isEmpty {
                        Text("No cards yet. Scan one, or add .raw card files.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(library.cards) { card in
                        Button {
                            onPick(card.url)
                        } label: {
                            Label(card.name, systemImage: "rectangle.on.rectangle")
                        }
                    }
                }
            }
            .navigationTitle("Insert Card")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }
            }
        }
    }
}
