import AppKit
import CryptoKit
import LocalAuthentication
import LocalAuthenticationEmbeddedUI

// The window that asks, and the unseal it approves. A Touch ID approval belongs to
// the process that evaluated it, so the same process draws the window and does the
// ECDH with the approved context. Nothing in the window approves by click or key:
// only the sensor. Deny, Esc and Cmd-. cancel.

let promptTimeout: TimeInterval = 60
let armDelay: TimeInterval = 1.5     // Full only: a finger already on the sensor must not approve it
let countdownSeconds: TimeInterval = 10

final class PromptWindow: NSWindow {
    var onCancel: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command, event.charactersIgnoringModifiers == "." {
            onCancel?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// What a refusal from the evaluation means: nobody approved, or Touch ID cannot be asked.
func classify(_ e: Error) -> Fail {
    if let f = e as? Fail { return f }
    var ns: NSError? = e as NSError
    while let n = ns {
        if n.domain == LAErrorDomain {
            switch LAError.Code(rawValue: n.code) {
            case .biometryLockout?: return .unavailable("Touch ID is locked after too many tries. Unlock with your password, then try again.")
            case .biometryNotAvailable?, .biometryNotEnrolled?, .passcodeNotSet?, .notInteractive?:
                return .unavailable("Touch ID is not available: \(n.localizedDescription)")
            default: return .cancelled
            }
        }
        if n.domain == NSOSStatusErrorDomain, [errSecUserCanceled, errSecAuthFailed, errSecInteractionNotAllowed].contains(OSStatus(n.code)) { return .cancelled }
        ns = n.userInfo[NSUnderlyingErrorKey] as? NSError
    }
    return .internal("\(e)")
}

/// What the error state of the window says: a short cause and a short fix.
func errorState(_ f: Fail, sealedBy: String) -> ErrorState {
    switch f {
    case .keyInvalid: return ErrorState(short: "Key no longer works", fix: "Sign in again with \(clean(sealedBy))")
    case .badBlob: return ErrorState(short: "Stored data was altered", fix: "Nothing was released")
    case .unavailable: return ErrorState(short: "Touch ID unavailable", fix: "Nothing was released")
    default: return ErrorState(short: "Something went wrong", fix: "Nothing was released")
    }
}

final class Prompt: NSObject {
    typealias Authenticate = (LAContext, @escaping (Bool, Error?) -> Void) -> Void

    let model: PanelModel
    let sealedBy: String
    let caller: Caller
    let authenticate: Authenticate
    let unseal: (LAContext) throws -> Data
    var timeout = promptTimeout
    var errorDwell: TimeInterval = 4    // the error state stays this long, or until dismissed
    var delay: TimeInterval
    /// Tests run without a window or any change of focus.
    var offscreen = false

    private let ctx = LAContext()
    private var window: PromptWindow?
    private var panel: PanelView?
    private var outcome: Result<Data, Fail>?
    private var started = false
    private var approved = false
    private var shownAt = Date()
    private var errorUntil: Date?
    private var errorOutcome: Fail?
    private var timer: Timer?
    private var signals: [DispatchSourceSignal] = []

    init(model: PanelModel, sealedBy: String, caller: Caller, authenticate: @escaping Authenticate, unseal: @escaping (LAContext) throws -> Data) {
        self.model = model
        self.sealedBy = sealedBy
        self.caller = caller
        self.authenticate = authenticate
        self.unseal = unseal
        delay = model.level == .full ? armDelay : 0.3
    }

    /// The real evaluation: approve use of the key, with the key's own flags, so the context satisfies it
    /// and the Secure Enclave does not ask again. The Secure Enclave, not this code, still decides.
    static let realAuthenticate: Authenticate = { ctx, reply in
        var e: Unmanaged<CFError>?
        guard let ac = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, [.privateKeyUsage, .biometryCurrentSet], &e) else {
            reply(false, e?.takeRetainedValue() as Error?)
            return
        }
        ctx.evaluateAccessControl(ac, operation: .useKeyKeyExchange, localizedReason: ctx.localizedReason, reply: reply)
    }

    // MARK: run

    func run() -> Result<Data, Fail> {
        let app = NSApplication.shared
        var previous: NSRunningApplication?
        if !offscreen {
            // Section 3 of the design: record the front app, activate as an accessory app (no Dock icon;
            // LSUIElement), float above everything. Hardware-tested: the sensor works.
            previous = NSWorkspace.shared.frontmostApplication
            app.setActivationPolicy(.accessory)
        }
        app.finishLaunching()
        ctx.localizedReason = "release a secret to " + clean(caller.name, max: 40)

        let glyph: NSView = offscreen ? NSView() : LAAuthenticationView(context: ctx, controlSize: .regular)
        showPanel(glyph: glyph, error: nil)
        if !offscreen, let window {
            window.level = .floating
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            // VoiceOver reads the request because it has the focus; an announcement would be talked over.
            window.initialFirstResponder = panel?.request
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(panel?.request)
            app.activate(ignoringOtherApps: true)
        }
        shownAt = Date()

        for sig in [SIGINT, SIGTERM, SIGHUP] {
            signal(sig, SIG_IGN)
            let s = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            s.setEventHandler { [weak self] in self?.cancel() }
            s.resume()
            signals.append(s)
        }
        let t = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t

        while outcome == nil {
            if let e = app.nextEvent(matching: .any, until: Date(timeIntervalSinceNow: 0.05), inMode: .default, dequeue: true) { app.sendEvent(e) }
        }

        timer?.invalidate()
        signals.forEach { $0.cancel() }
        if case .failure = outcome! { ctx.invalidate() }
        if !offscreen {
            teardown(app)
            restoreFocus(previous)
        }
        return outcome!
    }

    // MARK: states

    private func showPanel(glyph: NSView, error: ErrorState?) {
        let p = PanelView(model: model, authView: glyph, target: self, cancel: #selector(cancelClicked), error: error)
        p.arming = delay < 1 || error != nil ? nil : delay
        p.onResize = { [weak self] in if let self, let w = self.window, let p = self.panel { self.resize(w, to: p.frame.size) } }
        panel = p
        guard !offscreen else { return }
        if let w = window {
            w.contentView = p
            w.makeFirstResponder(p.request)
            resize(w, to: p.frame.size)
            return
        }
        let screen = NSScreen.main ?? NSScreen.screens[0]
        let sf = screen.visibleFrame
        let w = PromptWindow(contentRect: NSRect(x: sf.midX - p.frame.width / 2, y: sf.midY - p.frame.height / 2 + sf.height / 8, width: p.frame.width, height: p.frame.height),
                             styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        w.title = "Touch ID request"   // not drawn: what VoiceOver calls the window
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { w.standardWindowButton(b)?.isHidden = true }
        w.isMovableByWindowBackground = true
        w.isReleasedWhenClosed = false
        w.contentView = p
        w.onCancel = { [weak self] in self?.cancel() }
        window = w
    }

    @objc private func cancelClicked() { cancel() }

    private func resize(_ w: NSWindow, to size: NSSize) {
        let top = w.frame.maxY
        w.setContentSize(size)
        w.setFrameTopLeftPoint(NSPoint(x: w.frame.minX, y: top))
    }

    func cancel() {
        guard outcome == nil else { return }
        finish(errorOutcome.map { .failure($0) } ?? .failure(.cancelled))
    }

    private func finish(_ r: Result<Data, Fail>) {
        guard outcome == nil else { return }
        outcome = r
    }

    private func tick() {
        guard outcome == nil else { return }
        let now = Date()
        if !stillThere(caller) { return finish(.failure(.cancelled)) }   // the caller is gone: nobody will read it
        if let until = errorUntil {
            if now >= until { cancel() }
            return
        }
        guard !approved else { return }
        let elapsed = now.timeIntervalSince(shownAt)
        if !started && elapsed >= delay {
            started = true
            panel?.arming = nil
            startAuth()
        }
        if !started, delay >= 1 { panel?.arming = delay - elapsed }
        let left = timeout - elapsed
        if left <= 0 { return finish(.failure(.timeout)) }
        panel?.countdown = left <= countdownSeconds ? left / countdownSeconds : nil
    }

    private func startAuth() {
        authenticate(ctx) { [weak self] ok, err in
            DispatchQueue.main.async {
                guard let self, self.outcome == nil, self.errorUntil == nil else { return }
                guard ok else { return self.refused(classify(err ?? Fail.cancelled)) }
                self.approved = true
                self.panel?.countdown = nil
                // The ECDH, off the main thread: if it needs UI in our view, the main loop must stay free to host it.
                DispatchQueue.global().async {
                    let r = Result { try self.unseal(self.ctx) }
                    DispatchQueue.main.async { self.unsealed(r) }
                }
            }
        }
    }

    private func refused(_ f: Fail) {
        if case .unavailable = f { return showError(f) }
        finish(.failure(f))
    }

    private func unsealed(_ r: Result<Data, Error>) {
        guard outcome == nil else { return }
        switch r {
        case .success(let plain):
            // The panel fades in 150 ms, not at all with Reduce Motion.
            if offscreen || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || window == nil { return finish(.success(plain)) }
            NSAnimationContext.runAnimationGroup({ c in c.duration = 0.15; self.window?.animator().alphaValue = 0 }, completionHandler: { self.finish(.success(plain)) })
        case .failure(let e):
            // The user approved, so a failure now is the key, not a refusal.
            var f = (e as? Fail) ?? .keyInvalid("the key could not be used: \(clean("\(e)", max: 100))")
            if case .internal = f { f = .keyInvalid(f.detail) }
            showError(f)
        }
    }

    /// The error state: cause and fix, for 4 s or until dismissed.
    private func showError(_ f: Fail) {
        approved = true
        errorOutcome = f
        errorUntil = Date().addingTimeInterval(errorDwell)
        let state = errorState(f, sealedBy: sealedBy)
        showPanel(glyph: NSView(), error: state)
        guard let window else { return }
        NSAccessibility.post(element: window, notification: .announcementRequested,
                             userInfo: [.announcement: state.short + ". " + state.fix, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    // MARK: leaving

    private func teardown(_ app: NSApplication) {
        // Detach the fingerprint view before the window goes: it is drawn by another process.
        window?.contentView = NSView()
        window?.orderOut(nil)
        window?.close()
        window = nil
        panel = nil
        app.setActivationPolicy(.prohibited)
        // The window server can lag the app: pump until it reports no window of ours, at most 500 ms.
        let deadline = Date(timeIntervalSinceNow: 0.5)
        while windowsOnScreen() > 0 && Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01))
        }
    }

    private func windowsOnScreen() -> Int {
        guard let list = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] else { return 0 }
        return list.filter { ($0[kCGWindowOwnerPID as String] as? Int32) == getpid() }.count
    }

    /// Gives focus back to the app that had it, and waits up to 500 ms for it to be frontmost again.
    private func restoreFocus(_ previous: NSRunningApplication?) {
        guard let previous, previous.processIdentifier != getpid(), !previous.isTerminated else { return }
        previous.activate(options: [])
        let deadline = Date(timeIntervalSinceNow: 0.5)
        while NSWorkspace.shared.frontmostApplication?.processIdentifier != previous.processIdentifier && Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01))
        }
    }
}
