import AVFoundation
import CoreGraphics
import Foundation
import GameController
import QuartzCore

struct GBAKeys: OptionSet {
    let rawValue: UInt32
    static let a = GBAKeys(rawValue: UInt32(MB_KEY_A))
    static let b = GBAKeys(rawValue: UInt32(MB_KEY_B))
    static let select = GBAKeys(rawValue: UInt32(MB_KEY_SELECT))
    static let start = GBAKeys(rawValue: UInt32(MB_KEY_START))
    static let right = GBAKeys(rawValue: UInt32(MB_KEY_RIGHT))
    static let left = GBAKeys(rawValue: UInt32(MB_KEY_LEFT))
    static let up = GBAKeys(rawValue: UInt32(MB_KEY_UP))
    static let down = GBAKeys(rawValue: UInt32(MB_KEY_DOWN))
    static let r = GBAKeys(rawValue: UInt32(MB_KEY_R))
    static let l = GBAKeys(rawValue: UInt32(MB_KEY_L))
}

/// Runs one game on a background thread.
final class EmulatorSession: ObservableObject {
    let request: LaunchRequest
    let stateURL: URL
    private let biosURL: URL?

    @Published private(set) var isEReader = false
    @Published private(set) var isGBA = true
    @Published private(set) var failed = false
    @Published var paused = false {
        didSet {
            lock.lock()
            pausedFlag = paused
            lock.unlock()
            if !paused {
                audio.resume()
            }
        }
    }
    @Published var fastForward = false {
        didSet {
            lock.lock()
            fastFlag = fastForward
            lock.unlock()
        }
    }
    @Published var notice: String?
    /// A game controller with a full set of buttons is connected.
    @Published private(set) var controllerConnected = false

    private var emu: OpaquePointer?
    private let lock = NSLock()
    private var running = false
    private var pausedFlag = false
    private var fastFlag = false
    private let finished = DispatchSemaphore(value: 0)

    private var touchKeys: GBAKeys = []
    private var padKeys: GBAKeys = []

    private var frame: [UInt32] = []
    private var frameWidth = 0
    private var frameHeight = 0
    private(set) var frameSerial = 0

    private let audio = AudioOutput()
    private var controllerObservers: [NSObjectProtocol] = []

    init(request: LaunchRequest, stateURL: URL, biosURL: URL?) {
        self.request = request
        self.stateURL = stateURL
        self.biosURL = biosURL
    }

    deinit {
        stop()
    }

    func start() {
        guard emu == nil, !failed else {
            return
        }
        let bios = biosURL?.path
        let made: OpaquePointer? = request.rom.path.withCString { rom in
            request.save.path.withCString { save in
                if let bios {
                    return bios.withCString { mb_create(rom, save, $0) }
                }
                return mb_create(rom, save, nil)
            }
        }
        duoLog("mb_create(\(request.rom.lastPathComponent), \(request.save.lastPathComponent)) -> \(made == nil ? "nil" : "ok")")
        guard let created = made else {
            failed = true
            return
        }
        emu = created
        isEReader = mb_is_ereader(created)
        isGBA = mb_platform(created) == Int32(MB_PLATFORM_GBA)
        duoLog("starting audio at \(mb_audio_rate(created)) Hz")
        audio.start(sampleRate: Double(mb_audio_rate(created)))
        duoLog("audio started")
        if let card = request.card {
            insertCard(card)
        }
        observeControllers()
        running = true
        duoLog("started, ereader=\(isEReader) gba=\(isGBA) fps=\(mb_frame_rate(created))")
        let thread = Thread { [weak self] in
            self?.runLoop()
        }
        thread.name = "Emulation"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    func stop() {
        guard let current = emu else {
            return
        }
        lock.lock()
        let wasRunning = running
        running = false
        lock.unlock()
        if wasRunning {
            finished.wait()
        }
        lock.lock()
        mb_destroy(current)
        emu = nil
        lock.unlock()
        audio.stop()
        for observer in controllerObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        controllerObservers = []
    }

    // MARK: - Emulation thread

    private func runLoop() {
        guard let emu else {
            finished.signal()
            return
        }
        let period = 1.0 / mb_frame_rate(emu)
        var next = CACurrentMediaTime()
        var samples = [Int16](repeating: 0, count: 8192 * 2)
        var frames = 0

        while true {
            lock.lock()
            if !running {
                lock.unlock()
                break
            }
            if pausedFlag {
                lock.unlock()
                Thread.sleep(forTimeInterval: 0.02)
                next = CACurrentMediaTime()
                continue
            }
            let fast = fastFlag
            mb_set_keys(emu, touchKeys.union(padKeys).rawValue)
            mb_run_frame(emu)
            copyFrame(from: emu)
            let count = samples.withUnsafeMutableBufferPointer { buffer in
                mb_read_audio(emu, buffer.baseAddress, 8192)
            }
            lock.unlock()
            frames += 1
            if frames == 1 || frames == 600 {
                let peak = samples.prefix(count * 2).map { abs(Int($0)) }.max() ?? 0
                duoLog("frame \(frames) ok, \(count) audio frames, peak level \(peak)")
            }

            if !fast {
                audio.push(samples, frames: count)
                // The game's clock and the speaker's drift apart a little. Instead of dropping or running
                // out of sound, run a touch slower when sound piles up and a touch faster when it runs low.
                let error = audio.fillError
                next += period * (1 + min(max(error * 0.02, -0.02), 0.02))
                let now = CACurrentMediaTime()
                if next > now {
                    Thread.sleep(forTimeInterval: next - now)
                } else if now - next > 0.25 {
                    next = now
                }
            } else {
                next = CACurrentMediaTime()
            }
        }
        finished.signal()
    }

    /// Called with the lock held.
    private func copyFrame(from emu: OpaquePointer) {
        var width: UInt32 = 0
        var height: UInt32 = 0
        mb_video_size(emu, &width, &height)
        let w = Int(width)
        let h = Int(height)
        let stride = Int(mb_video_stride(emu))
        guard w > 0, h > 0, let src = mb_video_buffer(emu) else {
            return
        }
        if frame.count != w * h {
            frame = [UInt32](repeating: 0, count: w * h)
        }
        frame.withUnsafeMutableBufferPointer { dst in
            for y in 0 ..< h {
                (dst.baseAddress! + y * w).update(from: src + y * stride, count: w)
            }
        }
        frameWidth = w
        frameHeight = h
        frameSerial &+= 1
    }

    /// The latest frame, for the screen view.
    func currentImage() -> CGImage? {
        lock.lock()
        let pixels = frame
        let w = frameWidth
        let h = frameHeight
        lock.unlock()
        guard w > 0, h > 0 else {
            return nil
        }
        let data = pixels.withUnsafeBufferPointer { Data(buffer: $0) }
        guard let provider = CGDataProvider(data: data as CFData) else {
            return nil
        }
        // mGBA writes XBGR8: bytes in memory are R, G, B, unused
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                       space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    // MARK: - Input

    func setTouchKeys(_ keys: GBAKeys) {
        lock.lock()
        touchKeys = keys
        lock.unlock()
    }

    private func setPadKeys(_ keys: GBAKeys) {
        lock.lock()
        padKeys = keys
        lock.unlock()
    }

    private func observeControllers() {
        let center = NotificationCenter.default
        controllerObservers.append(center.addObserver(forName: .GCControllerDidConnect, object: nil, queue: .main) { [weak self] note in
            if let controller = note.object as? GCController {
                self?.attach(controller)
            }
            self?.updateControllerConnected()
        })
        controllerObservers.append(center.addObserver(forName: .GCControllerDidDisconnect, object: nil, queue: .main) { [weak self] _ in
            self?.setPadKeys([])
            self?.updateControllerConnected()
        })
        GCController.controllers().forEach(attach)
        updateControllerConnected()
    }

    private func updateControllerConnected() {
        controllerConnected = GCController.controllers().contains { $0.extendedGamepad != nil }
    }

    private func attach(_ controller: GCController) {
        guard let pad = controller.extendedGamepad else {
            return
        }
        pad.valueChangedHandler = { [weak self] pad, _ in
            var keys: GBAKeys = []
            if pad.buttonA.isPressed { keys.insert(.a) }
            if pad.buttonB.isPressed || pad.buttonX.isPressed { keys.insert(.b) }
            if pad.buttonY.isPressed { keys.insert(.a) }
            if pad.leftShoulder.isPressed || pad.leftTrigger.isPressed { keys.insert(.l) }
            if pad.rightShoulder.isPressed || pad.rightTrigger.isPressed { keys.insert(.r) }
            if pad.buttonMenu.isPressed { keys.insert(.start) }
            if pad.buttonOptions?.isPressed == true { keys.insert(.select) }
            let x = pad.dpad.xAxis.value + pad.leftThumbstick.xAxis.value
            let y = pad.dpad.yAxis.value + pad.leftThumbstick.yAxis.value
            if x < -0.5 { keys.insert(.left) }
            if x > 0.5 { keys.insert(.right) }
            if y > 0.5 { keys.insert(.up) }
            if y < -0.5 { keys.insert(.down) }
            self?.setPadKeys(keys)
        }
    }

    // MARK: - Menu actions

    func insertCard(_ url: URL) {
        guard let data = try? Data(contentsOf: url) else {
            notice = "Couldn't read \(url.lastPathComponent)."
            return
        }
        lock.lock()
        let ok = emu.map { e in data.withUnsafeBytes { mb_queue_card(e, $0.baseAddress, data.count) } } ?? false
        lock.unlock()
        notice = ok
            ? "\u{201C}\(url.deletingPathExtension().lastPathComponent)\u{201D} is in the reader. Choose Scan Card in the e-Reader menu."
            : "Cards can only be used with the e-Reader."
    }

    func reset() {
        lock.lock()
        if let emu {
            mb_reset(emu)
        }
        lock.unlock()
    }

    func saveState() {
        lock.lock()
        let ok = emu.map { mb_save_state($0, stateURL.path) } ?? false
        lock.unlock()
        notice = ok ? "State saved." : "Couldn't save the state."
    }

    func loadState() {
        guard FileManager.default.fileExists(atPath: stateURL.path) else {
            notice = "No saved state yet."
            return
        }
        lock.lock()
        let ok = emu.map { mb_load_state($0, stateURL.path) } ?? false
        lock.unlock()
        notice = ok ? "State loaded." : "Couldn't load the state."
    }
}

/// Plays the emulator's stereo samples. The engine converts from the core's rate to the device's.
final class AudioOutput {
    private let engine = AVAudioEngine()
    private var node: AVAudioSourceNode?
    private let lock = NSLock()
    private var ring = [Int16](repeating: 0, count: 32768 * 2)
    private var readIndex = 0
    private var available = 0
    /// How much sound to keep queued: enough to ride out a late frame, little enough to feel immediate.
    private var targetBuffered = 2048
    private var maxBuffered = 8192
    /// False until enough sound is queued to start, and again after running dry.
    private var primed = false
    private var lastLeft: Float = 0
    private var lastRight: Float = 0
    private var observers: [NSObjectProtocol] = []

    func start(sampleRate: Double) {
        guard sampleRate > 0, let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2) else {
            return
        }
        targetBuffered = Int(sampleRate * 0.06)
        maxBuffered = Int(sampleRate * 0.25)
        try? AVAudioSession.sharedInstance().setPreferredIOBufferDuration(0.01)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try? AVAudioSession.sharedInstance().setActive(true)
        let node = AVAudioSourceNode(format: format) { [weak self] _, _, frameCount, bufferList -> OSStatus in
            let buffers = UnsafeMutableAudioBufferListPointer(bufferList)
            guard buffers.count >= 2,
                  let left = buffers[0].mData?.assumingMemoryBound(to: Float.self),
                  let right = buffers[1].mData?.assumingMemoryBound(to: Float.self) else {
                return noErr
            }
            self?.pull(left: left, right: right, frames: Int(frameCount))
            return noErr
        }
        self.node = node
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        startEngine()
        // iOS stops the engine after a call, an alarm or a headphone change; start it again
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            duoLog("audio configuration changed, restarting")
            self?.startEngine()
        })
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init)
            if type == .ended {
                duoLog("audio interruption ended, restarting")
                self?.startEngine()
            }
        })
    }

    private func startEngine() {
        guard node != nil, !engine.isRunning else {
            return
        }
        try? AVAudioSession.sharedInstance().setActive(true)
        do {
            try engine.start()
        } catch {
            duoLog("audio engine failed to start: \(error)")
        }
    }

    /// Call when the app comes back to the front, in case the engine was stopped meanwhile.
    func resume() {
        startEngine()
    }

    func stop() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        engine.stop()
        if let node {
            engine.detach(node)
        }
        node = nil
    }

    func push(_ samples: [Int16], frames: Int) {
        guard frames > 0 else {
            return
        }
        lock.lock()
        let capacity = ring.count / 2
        var writeIndex = (readIndex + available) % capacity
        for i in 0 ..< frames {
            ring[writeIndex * 2] = samples[i * 2]
            ring[writeIndex * 2 + 1] = samples[i * 2 + 1]
            writeIndex = (writeIndex + 1) % capacity
        }
        available = min(available + frames, capacity)
        // only if the game got far ahead (after a stall), skip back to the normal amount
        if available > maxBuffered {
            let drop = available - targetBuffered
            readIndex = (readIndex + drop) % capacity
            available -= drop
        }
        lock.unlock()
    }

    /// How far the queued sound is from the target, as a fraction of it: above 0 means too much.
    var fillError: Double {
        lock.lock()
        let level = available
        let target = targetBuffered
        lock.unlock()
        return Double(level - target) / Double(max(target, 1))
    }

    private func pull(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int) {
        lock.lock()
        let capacity = ring.count / 2
        if !primed && available >= targetBuffered / 2 {
            primed = true
        }
        let n = primed ? min(frames, available) : 0
        for i in 0 ..< n {
            left[i] = Float(ring[readIndex * 2]) / 32768
            right[i] = Float(ring[readIndex * 2 + 1]) / 32768
            readIndex = (readIndex + 1) % capacity
        }
        available -= n
        if n < frames {
            // ran dry: wait for a little sound to queue up again before playing
            primed = false
        }
        lock.unlock()
        if n > 0 {
            lastLeft = left[n - 1]
            lastRight = right[n - 1]
        }
        // fade out instead of cutting to silence, which would click
        for i in n ..< frames {
            lastLeft *= 0.995
            lastRight *= 0.995
            left[i] = lastLeft
            right[i] = lastRight
        }
    }
}
