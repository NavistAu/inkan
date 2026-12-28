import AppKit
import CryptoKit
import LocalAuthentication
import LocalAuthenticationEmbeddedUI

// The window that asks, and the unseal it approves. A Touch ID approval belongs to
// the process that evaluated it, so the same process draws the window and does the
// ECDH with the approved context. Nothing in the window approves by click or key:
// only the sensor. Deny, Esc and Cmd-. cancel.

let promptTimeout: TimeInterval = .infinity   // a request waits for the person; only Deny, the sensor or its caller going ends it
let armDelay: TimeInterval = 1.5     // Full, or straight after another approval: a finger already on the sensor must not approve it
let narrowDelay: TimeInterval = 0.6
let countdownSeconds: TimeInterval = 10

final class PromptWindow: NSWindow {
    var onCancel: (() -> Void)?
    var onNav: ((DetailNavAction) -> Void)?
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
    override func keyDown(with event: NSEvent) {
        if let action = mapDetailKey(event) {
            onNav?(action)
            return
        }
        super.keyDown(with: event)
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

/// Does any listed window lie over f? Our own, invisible ones, and those of a program `exempt` accepts do not count.
func coveredBy(_ list: [[String: Any]], _ f: CGRect, exempt: (pid_t) -> Bool) -> Bool {
    list.contains { d in
        guard let pid = d[kCGWindowOwnerPID as String] as? Int32, pid != getpid(), (d[kCGWindowAlpha as String] as? Double ?? 1) > 0,
              let b = d[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: b), r.intersects(f) else { return false }
        return !exempt(pid)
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
    /// The agent's: the focus when the person asked for the window, the policy it goes back to, and its client gone.
    var focus: Focus?
    var leaveAs: NSApplication.ActivationPolicy = .prohibited
    var alsoGone: () -> Bool = { false }
    private static var launched = false

    private let ctx = LAContext()
    private var window: PromptWindow?
    private var panel: PanelView?
    private var detailWindow: DetailWindow?
    private var detailView: DetailView?
    private var selectedIndex: Int?
    private var detailCache: [Int: [VerifiedBlock]] = [:]
    private var activeDetailToken = 0
    private var outcome: Result<Data, Fail>?
    private var started = false
    private var approved = false
    private var shownAt = Date()
    private var clearSince = Date()      // since when all of the window could be seen
    private var errorUntil: Date?
    private var errorOutcome: Fail?
    private var timer: Timer?
    private var signals: [DispatchSourceSignal] = []
    private var activeObserver: NSObjectProtocol?

    init(model: PanelModel, sealedBy: String, caller: Caller, authenticate: @escaping Authenticate, unseal: @escaping (LAContext) throws -> Data, soon: Bool = false) {
        self.model = model
        self.sealedBy = sealedBy
        self.caller = caller
        self.authenticate = authenticate
        self.unseal = unseal
        delay = model.level == .full || soon ? armDelay : narrowDelay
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
        if !Prompt.launched { app.finishLaunching(); Prompt.launched = true }
        ctx.localizedReason = "release a secret to " + clean(caller.name, max: 40)

        let glyph: NSView = offscreen ? NSView() : LAAuthenticationView(context: ctx, controlSize: .regular)
        showPanel(glyph: glyph, error: nil)
        if !offscreen, let window {
            window.level = .screenSaver   // over anything an ordinary program floats
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            // By default it comes to the front without the keyboard: whoever is typing elsewhere goes on typing there.
            // The person may choose otherwise in Settings. With VoiceOver on it takes the focus, so that VoiceOver
            // reads the request; an announcement would be talked over.
            let focus = focusBehaviour(self.focus ?? loadConfig().focus, voiceOver: NSWorkspace.shared.isVoiceOverEnabled)
            window.initialFirstResponder = panel?.request
            if focus == .forward {
                window.makeKeyAndOrderFront(nil)
                window.makeFirstResponder(panel?.request)
                app.activate(ignoringOtherApps: true)
            } else {
                window.orderFrontRegardless()
            }
            joinAppSwitcher(app, behind: focus == .background ? previous : nil, regular: focus != .hidden)
        }
        shownAt = Date()
        clearSince = shownAt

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
        for sig in [SIGINT, SIGTERM, SIGHUP] { signal(sig, SIG_DFL) }   // the agent goes on, and launchd must still stop it
        if let activeObserver { NotificationCenter.default.removeObserver(activeObserver) }
        ctx.invalidate()   // on success too: the agent lives on. Not enough alone (phase 0): it also drops the window's keys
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
        p.onResize = { [weak self] in
            if let self, let w = self.window, let p = self.panel {
                self.resize(w, to: p.frame.size)
                self.repositionDetailWindow()
            }
        }
        p.onSelectRow = { [weak self] idx in self?.toggleDetail(for: idx) }
        panel = p
        guard !offscreen else { return }
        if let w = window {
            closeDetailWindow()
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
        w.onNav = { [weak self] action in self?.handleNav(action) }
        window = w
    }

    // MARK: detail companion window

    private func handleNav(_ action: DetailNavAction) {
        guard outcome == nil, errorUntil == nil, let items = panel?.flatItems, !items.isEmpty else { return }
        let isOpen = detailWindow?.isVisible == true
        switch action {
        case .close:
            closeDetailWindow()
        case .pageUp:
            if isOpen { detailView?.scrollPage(down: false) }
        case .pageDown:
            if isOpen { detailView?.scrollPage(down: true) }
        case .next:
            let next = selectedIndex.map { min(items.count - 1, $0 + 1) } ?? 0
            selectedIndex = next
            panel?.selectedIndex = next
            if isOpen { openDetail(for: next) }
        case .prev:
            let prev = selectedIndex.map { max(0, $0 - 1) } ?? 0
            selectedIndex = prev
            panel?.selectedIndex = prev
            if isOpen { openDetail(for: prev) }
        case .open:
            let idx = selectedIndex ?? items.firstIndex(where: { $0.detail != nil }) ?? 0
            selectedIndex = idx
            panel?.selectedIndex = idx
            if items[idx].detail != nil || isOpen { openDetail(for: idx) }
        case .toggle:
            if let idx = selectedIndex {
                if isOpen { closeDetailWindow() }
                else if items[idx].detail != nil { openDetail(for: idx) }
            } else if let first = items.firstIndex(where: { $0.detail != nil }) {
                selectedIndex = first
                panel?.selectedIndex = first
                openDetail(for: first)
            }
        }
    }

    private func toggleDetail(for index: Int) {
        guard outcome == nil, errorUntil == nil else { return }
        if detailWindow?.isVisible == true, selectedIndex == index {
            closeDetailWindow()
            return
        }
        selectedIndex = index
        panel?.selectedIndex = index
        openDetail(for: index)
    }

    private func openDetail(for index: Int) {
        guard !offscreen, let w = window, let items = panel?.flatItems, items.indices.contains(index) else { return }
        let item = items[index]
        let header = DetailHeaderState(itemTitle: item.item, index: index, total: items.count, hasDetail: item.detail != nil)
        let sf = (w.screen ?? NSScreen.main ?? NSScreen.screens[0]).visibleFrame
        let targetH = max(360, min(w.frame.height, sf.height - 40))

        func render(_ blocks: [VerifiedBlock]?) {
            let v = DetailView(header: header, blocks: blocks, width: detailWidth, height: targetH,
                               onPrev: { [weak self] in self?.handleNav(.prev) },
                               onNext: { [weak self] in self?.handleNav(.next) },
                               onClose: { [weak self] in self?.closeDetailWindow() })
            self.detailView = v
            if let dw = self.detailWindow {
                dw.contentView = v
            } else {
                let dw = DetailWindow(contentRect: NSRect(x: 0, y: 0, width: detailWidth, height: targetH),
                                      styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
                dw.title = "Item details"
                dw.titlebarAppearsTransparent = true
                dw.titleVisibility = .hidden
                for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { dw.standardWindowButton(b)?.isHidden = true }
                dw.isReleasedWhenClosed = false
                dw.level = .screenSaver
                dw.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
                dw.contentView = v
                dw.onCancel = { [weak self] in self?.cancel() }
                dw.onNav = { [weak self] action in self?.handleNav(action) }
                self.detailWindow = dw
                w.addChildWindow(dw, ordered: .above)
            }
            self.repositionDetailWindow()
            self.detailWindow?.orderFrontRegardless()
        }

        activeDetailToken += 1
        let token = activeDetailToken
        guard let rawBlocks = item.detail else {
            render(nil)
            return
        }
        if let cached = detailCache[index] {
            render(cached)
            announceDetail(itemTitle: item.item, blocks: cached)
            return
        }
        render(nil)
        verifyBlocksAsync(rawBlocks) { [weak self] verified in
            guard let self, self.outcome == nil, self.activeDetailToken == token, self.detailWindow?.isVisible == true else { return }
            self.detailCache[index] = verified
            render(verified)
            self.announceDetail(itemTitle: item.item, blocks: verified)
        }
    }

    private func announceDetail(itemTitle: String, blocks: [VerifiedBlock]) {
        guard let dw = detailWindow else { return }
        let summary: String
        if let bad = blocks.first(where: { if case .mismatch = $0.trust { return true }; return false }),
           case .mismatch(let why) = bad.trust {
            summary = "Warning: \(why)."
        } else if blocks.contains(where: { if case .verified = $0.trust { return true }; return false }) {
            summary = "Verified on disk."
        } else {
            summary = "From caller."
        }
        NSAccessibility.post(element: dw, notification: .announcementRequested,
                             userInfo: [.announcement: "Showing details for \(itemTitle). \(summary)", .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }

    private func repositionDetailWindow() {
        guard let w = window, let dw = detailWindow else { return }
        let sf = (w.screen ?? NSScreen.main ?? NSScreen.screens[0]).visibleFrame
        let (newMain, newDetail) = dockFrames(main: w.frame, detailSize: NSSize(width: detailWidth, height: w.frame.height), visible: sf)
        if newMain.origin != w.frame.origin { w.setFrameOrigin(newMain.origin) }
        dw.setFrame(newDetail, display: true)
    }

    private func closeDetailWindow() {
        activeDetailToken += 1
        if let dw = detailWindow {
            window?.removeChildWindow(dw)
            dw.orderOut(nil)
            dw.close()
        }
        detailWindow = nil
        detailView = nil
    }

    @objc private func cancelClicked() { cancel() }

    private func resize(_ w: NSWindow, to size: NSSize) {
        let top = w.frame.maxY
        w.setContentSize(size)
        let bottom = (w.screen ?? NSScreen.main)?.visibleFrame.minY ?? 0
        w.setFrameTopLeftPoint(NSPoint(x: w.frame.minX, y: max(top, bottom + w.frame.height)))   // DENY stays on the screen
    }

    private func wholeWindowOnScreen() -> Bool {
        guard let f = window?.frame else { return offscreen }
        return [NSPoint(x: f.minX, y: f.minY), NSPoint(x: f.maxX - 1, y: f.minY), NSPoint(x: f.minX, y: f.maxY - 1), NSPoint(x: f.maxX - 1, y: f.maxY - 1)]
            .allSatisfy { p in NSScreen.screens.contains { $0.frame.contains(p) } }
    }

    /// True if another program's window lies over ours (either the main panel or an open detail drawer).
    /// Apple's own system programs, which nothing else can draw in, do not count (the cursor, VoiceOver).
    private func covered() -> Bool {
        let top = NSScreen.screens.first?.frame.maxY ?? 0   // the window list counts down from the first screen's top
        func isCovered(_ win: NSWindow?) -> Bool {
            guard let w = win, w.isVisible, w.windowNumber > 0,
                  let list = CGWindowListCopyWindowInfo([.optionOnScreenAboveWindow], CGWindowID(w.windowNumber)) as? [[String: Any]] else { return false }
            let f = CGRect(x: w.frame.minX, y: top - w.frame.maxY, width: w.frame.width, height: w.frame.height)
            return coveredBy(list, f) { procPath($0)?.hasPrefix("/System/") == true }
        }
        return isCovered(window) || isCovered(detailWindow)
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
        if !stillThere(caller) || alsoGone() { return finish(.failure(.cancelled)) }   // the caller is gone: nobody will read it
        if let until = errorUntil {
            if now >= until { cancel() }
            return
        }
        guard !approved else { return }
        let elapsed = now.timeIntervalSince(shownAt)
        if !started, !wholeWindowOnScreen() || covered() {
            clearSince = now
            window?.orderFrontRegardless()
        }
        // Once the sensor works, a window over ours (a screenshot tool's overlay) does not deny by being there:
        // a touch made while covered does, checked when Touch ID answers (startAuth).
        let clear = now.timeIntervalSince(clearSince)
        if !started && clear >= delay {
            started = true
            panel?.arming = nil
            startAuth()
        }
        if !started, delay >= 1 { panel?.arming = delay - clear }
        let left = timeout - elapsed
        if left <= 0 { return finish(.failure(.timeout)) }
        panel?.countdown = left <= countdownSeconds ? left / countdownSeconds : nil
    }

    private func startAuth() {
        authenticate(ctx) { [weak self] ok, err in
            DispatchQueue.main.async {
                guard let self, self.outcome == nil, self.errorUntil == nil else { return }
                guard ok else { return self.refused(classify(err ?? Fail.cancelled)) }
                if self.covered() { return self.finish(.failure(.cancelled)) }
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
        closeDetailWindow()
        // Detach the fingerprint view before the window goes: it is drawn by another process.
        window?.contentView = NSView()
        window?.orderOut(nil)
        window?.close()
        window = nil
        panel = nil
        app.setActivationPolicy(leaveAs)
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

    /// In the Cmd-Tab switcher (regular), one Cmd-Tab away: a regular app while it asks, active for a moment and then
    /// behind the app that had the keyboard (previous). Cmd-Tab to it, or the menu's shortcut, gives the window the
    /// keyboard; then Esc denies. Not regular: out of Cmd-Tab, reached by the shortcut only.
    private func joinAppSwitcher(_ app: NSApplication, behind previous: NSRunningApplication?, regular: Bool) {
        if regular { app.setActivationPolicy(.regular) }
        // The first activation is ours, to enter the switcher: it hands the keyboard straight back. Any later one is
        // the person switching here.
        var handBack = regular && previous.map { $0.processIdentifier != getpid() && !$0.isTerminated } == true
        activeObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: app, queue: .main) { [weak self] _ in
            if handBack {
                handBack = false
                previous?.activate(options: [])
            } else {
                self?.takeKeyboard()
            }
        }
        if handBack { app.activate(ignoringOtherApps: true) }
    }

    func takeKeyboard() {
        guard let window else { return }
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(panel?.request)
        NSApplication.shared.activate(ignoringOtherApps: true)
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
