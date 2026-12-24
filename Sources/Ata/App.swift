import AppKit
import SwiftUI

/// Process entry. `--mcp` is handled here, before `NSApplication` starts, so the
/// child an agent launches shows no Dock icon and no menu bar icon, and never
/// reaches `endStaleCopies()` — that would quit the Ata the person is using.
@main
enum AtaMain {
    static func main() {
        if AgentServer.requested {
            AgentServer.run()
        }
        // Not while drawing screenshots: that run promises to change no setting.
        if !Snapshots.requested { MenuBarPlace.askForTheClockSide() }
        AtaApp.main()
    }
}

struct AtaApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var store = AppStore.shared
    @AppStorage(Pref.dockIcon) private var dockIcon = false
    @AppStorage(Pref.menuBarIcon) private var menuBarIcon = true

    /// Hidden only when the Dock icon is there instead; `Presence` keeps that
    /// invariant, and this reads it so the two settings can never leave Ata
    /// running with no icon anywhere.
    private var showsMenuBarIcon: Binding<Bool> {
        Binding(get: { !dockIcon || menuBarIcon }, set: { menuBarIcon = $0 })
    }

    var body: some Scene {
        MenuBarExtra(isInserted: showsMenuBarIcon) {
            PopoverView()
                .environmentObject(store)
                .environmentObject(store.setup)
        } label: {
            MenuBarLabel()
                .environmentObject(store)
        }
        .menuBarExtraStyle(.window)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var launchedAsLoginItem = false
    private var quitKeyMonitor: Any?

    /// The launch event is only there to read this early.
    func applicationWillFinishLaunching(_ notification: Notification) {
        let event = NSAppleEventManager.shared().currentAppleEvent
        launchedAsLoginItem = event?.eventID == AEEventID(kAEOpenApplication)
            && event?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue
                == OSType(keyAELaunchedAsLogInItem)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        ProGate.presentPaywall = { feature in
            WindowManager.shared.showPro(trigger: .feature, feature: feature)
        }
        if Snapshots.requested {
            Snapshots.run()
            return
        }
        // `--diagnose` is run while Ata is already open, to ask what it can see.
        // Ending that copy first would close the app the person is using.
        if Diagnostics.requested {
            Diagnostics.run()
            return
        }
        endStaleCopies()
        if Updater.commandLineRequested {
            Updater.shared.runFromCommandLine()
            return
        }
        // Before anything reads a setting: the shortcut below has a default.
        Pref.registerDefaults()
        Metrics.settleEarlierChoice()
        // After the line above, which reads the step in the old numbers.
        OnboardingMigration.migrate(steps: OnboardingMigration.mac)
        Funnel.finishRestart(authorized: SystemAudioPermission.status == .authorized)
        Notifier.shared.setUp()
        ProAccess.shared.start()
        LicenceStore.shared.applySaved()
        LicenceStore.shared.startChecking()
        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(handleGetURL(_:withReplyEvent:)),
            forEventClass: AEEventClass(kInternetEventClass),
            andEventID: AEEventID(kAEGetURL))
        // Before the Dock policy: an older install may have the Dock icon on,
        // which is what made closing a window look like it did nothing and
        // made Quit take the menu bar icon with it.
        Pref.applyMenuBarHome()
        if Pref.retireOpenAI() {
            Task.detached { Keychain.set(nil, for: Keychain.retiredOpenAIKey) }
        }
        Presence.apply()
        // Whatever app you are in, and whether or not the icon is reachable.
        Hotkey.reload { AppStore.shared.toggleRecording() }
        CalendarWatcher.shared.start()
        let store = AppStore.shared
        store.bootstrap()
        CloudUpload.shared.start()
        watchQuitKey()
        forgetQuitKeyInMenu()
        // Read once: it belongs to the restart that wrote it.
        let resumes = Pref.d.bool(forKey: Pref.onboardingResume)
        Pref.d.removeObject(forKey: Pref.onboardingResume)
        if LaunchWindow.showsSetup(onboarded: Pref.d.bool(forKey: Pref.onboarded), resumes: resumes,
                                   arguments: CommandLine.arguments, loginItemEvent: launchedAsLoginItem,
                                   loginItemOn: store.setup.launchAtLogin,
                                   uptime: ProcessInfo.processInfo.systemUptime) {
            WindowManager.shared.showOnboarding()
        } else if Pref.d.bool(forKey: Pref.onboarded),
                  LaunchWindow.shows(arguments: CommandLine.arguments, loginItemEvent: launchedAsLoginItem,
                                     loginItemOn: store.setup.launchAtLogin,
                                     uptime: ProcessInfo.processInfo.systemUptime) {
            WindowManager.shared.showMain()
        }
    }

    /// Seen before the menus, so it works with no menu bar showing as well.
    private func watchQuitKey() {
        quitKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if QuitKey.closesWindows(characters: event.charactersIgnoringModifiers, modifiers: event.modifierFlags) {
                MainActor.assumeIsolated { WindowManager.shared.closeAll() }
                return nil
            }
            // A menu bar app has no File menu to give it ⌘W.
            if QuitKey.closesOneWindow(characters: event.charactersIgnoringModifiers, modifiers: event.modifierFlags),
               let window = NSApp.keyWindow {
                window.performClose(nil)
                return nil
            }
            return event
        }
    }

    /// In the Dock, Ata has a menu bar with a Quit item that still quits; it just
    /// must not advertise ⌘Q. SwiftUI can rebuild the menu, hence each time.
    func applicationDidBecomeActive(_ notification: Notification) {
        forgetQuitKeyInMenu()
    }

    private func forgetQuitKeyInMenu() {
        let items = NSApp.mainMenu?.items.compactMap(\.submenu).flatMap(\.items) ?? []
        for item in items where item.action == #selector(NSApplication.terminate(_:)) {
            item.keyEquivalent = ""
            item.keyEquivalentModifierMask = []
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls { route(url) }
    }

    /// `ata://licence?key=` from the page shown after Stripe checkout. The Apple
    /// event and `application(_:open:)` can both arrive for one click.
    @objc private func handleGetURL(_ event: NSAppleEventDescriptor, withReplyEvent: NSAppleEventDescriptor) {
        guard let raw = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue,
              let url = URL(string: raw) else { return }
        route(url)
    }

    /// `ata://campaign?c=` from the download page only leaves a note for the
    /// daily count. Everything else is for the licence, as it always was.
    private func route(_ url: URL) {
        if url.host?.lowercased() == "campaign" {
            CampaignLink.apply(url)
        } else {
            openLicence(url)
        }
    }

    private var lastLicenceURL = ""
    private var lastLicenceAt = Date.distantPast

    private func openLicence(_ url: URL) {
        guard url.scheme?.lowercased() == "ata", url.host?.lowercased() == "licence" else { return }
        let stamp = url.absoluteString
        if stamp == lastLicenceURL, Date().timeIntervalSince(lastLicenceAt) < 2 { return }
        lastLicenceURL = stamp
        lastLicenceAt = Date()
        Task { @MainActor in
            WindowManager.shared.showPro(trigger: .settings, enterKey: true)
            await LicenceStore.shared.activate(url: url)
        }
    }

    /// Opening Ata while it is already running — from Spotlight, the Dock, the
    /// Finder, or `open -a Ata` — shows its window. It used to do nothing at
    /// all, which left a menu bar icon the system had hidden as the only way in.
    /// This is the one route that works however the icons are set, so it is
    /// wired up whether or not Ata is in the Dock.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        // Not `hasVisibleWindows`: the menu bar's own panel can count as one.
        WindowManager.shared.showFrontmostOrMain()
        return true
    }

    /// Closing the welcome window, Settings or a meeting must not quit Ata.
    /// The menu bar icon is the app; Quit Ata is what stops it.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Whatever is quitting Ata: the last words typed are waiting on a timer.
        WindowManager.shared.saveOpenNotes()
        AppStore.shared.setup.keepDownloadForLater()
        // A live recording, or a meeting stopped a moment ago whose files are
        // still closing, needs an asynchronous shutdown. Anything else quits at
        // once: replying later from a Task deadlocks when terminate() itself was
        // called from a Task — the updater does exactly that — and left the old
        // copy hung beside the new one after every update. The updater refuses
        // to install while either is true, so it never takes this path.
        let store = AppStore.shared
        guard QuitShutdown.waits(recording: store.phase == .recording, finishing: store.isFinishing) else {
            LocalEngine.terminateAll()
            return .terminateNow
        }
        Task { @MainActor in
            await store.prepareForQuit()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    /// Not reached by a crash, which is how the updater tells the two apart.
    func applicationWillTerminate(_ notification: Notification) {
        UpdateTrial.quitCleanly()
    }

    /// Ends any other copy of Ata running from this same app bundle — typically
    /// the pre-update copy, which Ata 2.1 and 2.2 left hung after updating.
    /// Two copies would also fight over the microphone and the meetings folder.
    private func endStaleCopies() {
        let me = NSRunningApplication.current
        guard let id = Bundle.main.bundleIdentifier else { return }
        // Compare resolved paths: URL equality trips over trailing slashes and /tmp vs /private/tmp.
        func resolved(_ url: URL?) -> String? { url?.resolvingSymlinksInPath().standardizedFileURL.path }
        let mine = resolved(Bundle.main.bundleURL)
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: id)
            where app.processIdentifier != me.processIdentifier && resolved(app.bundleURL) == mine {
            NSLog("Ata: ending a stale copy (pid \(app.processIdentifier))")
            // Ask first, so a healthy copy closes any recording properly; a pre-update
            // copy from 2.1/2.2 is hung mid-quit and never answers, so force it after a moment.
            app.terminate()
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                if !app.isTerminated { app.forceTerminate() }
            }
        }
    }
}

/// Regular windows (welcome and settings), managed by hand so they always come to the front.
@MainActor
final class WindowManager {
    static let shared = WindowManager()
    private var onboarding: NSWindow?
    private var settings: NSWindow?
    private var main: NSWindow?
    private var pro: NSWindow?
    private var meetings: [String: (window: NSWindow, model: MeetingModel, closing: NSObjectProtocol)] = [:]

    var isOnboardingOpen: Bool { onboarding != nil }

    /// `step` opens it somewhere in particular: the welcome for a review from
    /// Settings, the permissions when a recording was refused for one. Without
    /// it the window picks up where setup was left.
    func showOnboarding(at step: OnboardingStep? = nil) {
        if let onboarding {
            comeForward(onboarding)
            return
        }
        let window = present(nil, title: L("Welcome to Ata"), size: OnboardingView.size) {
            OnboardingView(startStep: step)
                .environmentObject(AppStore.shared)
                .environmentObject(AppStore.shared.setup)
        }
        onboarding = window
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window,
                                               queue: .main) { _ in
            // Closing it is not finishing it: only the last step's button is.
            // Drop the view, the way a meeting window does. The welcome screen's
            // poll otherwise keeps firing after the window is gone.
            MainActor.assumeIsolated {
                WindowManager.shared.forgetOnboarding()
                // How far setup got, for anyone who said yes in it. The next
                // regular try is six hours away.
                Metrics.sendIfDue()
            }
        }
    }

    private func forgetOnboarding() {
        guard let window = onboarding else { return }
        onboarding = nil
        window.contentView = nil
    }

    func reloadOpenMeetings() {
        for open in meetings.values { open.model.reload() }
    }

    func closeOnboarding() {
        onboarding?.close()
    }

    /// Everything Ata has open. ⌘Q comes here.
    func closeAll() {
        for window in allWindows where window.isVisible { window.close() }
        NSApp.keyWindow?.close() // the menu bar's panel, when that is what's in front
    }

    func saveOpenNotes() {
        for open in meetings.values { open.model.saveNotes() }
    }

    func showFrontmostOrMain() {
        if let window = allWindows.first(where: \.isVisible) {
            comeForward(window)
        } else {
            showMain()
        }
    }

    private var allWindows: [NSWindow] {
        [onboarding, settings, main, pro].compactMap { $0 } + meetings.values.map(\.window)
    }

    /// The Mac paywall. `enterKey` opens the licence field; it stays hidden
    /// until `AtaLicenceURL` is set, whatever this asks.
    func showPro(trigger: Funnel.Trigger, enterKey: Bool = false, feature: ProFeature? = nil) {
        Funnel.count(.paywallShown(trigger))
        LicenceStore.shared.revealKeyField = enterKey
        PaywallFocus.shared.feature = feature
        if let pro {
            comeForward(pro)
            return
        }
        let window = present(nil, title: L("Ata Pro"), size: NSSize(width: MacPaywall.width, height: MacPaywall.height)) {
            MacPaywall()
                .environmentObject(AppStore.shared)
        }
        pro = window
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window,
                                               queue: .main) { _ in
            MainActor.assumeIsolated { WindowManager.shared.forgetPro() }
        }
    }

    func closePro() {
        pro?.close()
    }

    private func forgetPro() {
        guard let window = pro else { return }
        pro = nil
        window.contentView = nil
    }

    /// The library window. `pane` selects Meetings, Insights or People, including
    /// when the window is already open. 900×620, and never smaller than 720×480.
    func showMain(pane: LibraryWindow.Pane? = nil) {
        if let pane { LibraryNavigation.shared.pane = pane }
        main = present(main, title: L("Ata"), size: LibraryWindow.opening, resizable: true) {
            LibraryWindow()
                .environmentObject(AppStore.shared)
                .environmentObject(AppStore.shared.setup)
        }
        main?.minSize = LibraryWindow.minSize
    }

    func showSettings() {
        settings = present(settings, title: L("Ata Settings"),
                           size: NSSize(width: SettingsView.width, height: SettingsView.height)) {
            SettingsView()
                .environmentObject(AppStore.shared)
                .environmentObject(AppStore.shared.setup)
        }
    }

    /// A meeting's own window, one per meeting. `play` starts the audio.
    /// `atMs` seeks there and plays, including when the window is already open.
    func showMeeting(_ id: String, play: Bool = false, atMs: Int? = nil, rename: Bool = false) {
        if let open = meetings[id] {
            comeForward(open.window)
            if rename { open.model.renaming = true }
            if let atMs { open.model.play(fromMs: atMs) }
            else if play { open.model.player.play() }
            return
        }
        let model = MeetingModel(id: id)
        let w = present(nil, title: model.meeting?.title ?? L("Meeting"), size: NSSize(width: 600, height: 720),
                        resizable: true) {
            MeetingView(model: model)
                .environmentObject(AppStore.shared)
        }
        if let last = meetings.values.map({ $0.window }).last {
            w.setFrameTopLeftPoint(w.cascadeTopLeft(from: NSPoint(x: last.frame.minX, y: last.frame.maxY)))
        }
        // Closing drops the view, which stops the audio and saves your notes.
        let closing = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification,
                                                             object: w, queue: .main) { _ in
            MainActor.assumeIsolated { WindowManager.shared.forgetMeeting(id) }
        }
        meetings[id] = (w, model, closing)
        // After the window is up: an alert asked for earlier has nothing to attach to.
        if rename { DispatchQueue.main.async { model.renaming = true } }
        if let atMs { model.play(fromMs: atMs) }
        else if play { model.player.play() }
    }

    /// The title isn't drawn, but Mission Control and VoiceOver read it.
    func retitle(_ id: String, _ title: String) {
        meetings[id]?.window.title = title
    }

    func closeMeeting(_ id: String) {
        meetings[id]?.window.close()
    }

    private func forgetMeeting(_ id: String) {
        guard let open = meetings.removeValue(forKey: id) else { return }
        NotificationCenter.default.removeObserver(open.closing)
        open.model.close()
        open.window.contentView = nil
    }

    private func present<V: View>(_ existing: NSWindow?, title: String, size: NSSize = NSSize(width: 520, height: 600),
                                  resizable: Bool = false, @ViewBuilder content: () -> V) -> NSWindow {
        if let existing {
            comeForward(existing)
            return existing
        }
        var style: NSWindow.StyleMask = [.titled, .closable, .fullSizeContentView]
        if resizable { style.formUnion([.resizable, .miniaturizable]) }
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                         styleMask: style,
                         backing: .buffered, defer: false)
        w.title = title
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.isMovableByWindowBackground = true
        w.isReleasedWhenClosed = false
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { _ in
            // The window is still visible during willClose. The Dock icon, if
            // AppKit promoted one, goes away once this is the last window.
            DispatchQueue.main.async { WindowManager.shared.restoreMenuBar() }
        }
        let host = NSHostingView(rootView: content())
        // A resizable window takes only its minimum size from SwiftUI, or the
        // view's ideal size would pin the window at that size.
        if resizable { host.sizingOptions = [.minSize] }
        w.contentView = host
        w.center()
        comeForward(w)
        return w
    }

    /// Brings a window forward without leaving Ata in the Dock. Ordering a
    /// window front promotes an accessory app to a regular one; with the Dock
    /// icon off, put that icon away again and keep the window key.
    private func comeForward(_ window: NSWindow) {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        // macOS may refuse an activation it did not expect, which would leave the
        // window behind others, where a menu bar app has no ⌘-Tab entry to find it.
        window.orderFrontRegardless()
        guard !Presence.showsDockIcon else { return }
        NSApp.setActivationPolicy(.accessory)
        window.makeKeyAndOrderFront(nil)
    }

    /// After the last window closes, Ata is a menu bar app again.
    fileprivate func restoreMenuBar() {
        if allWindows.contains(where: \.isVisible) { return }
        Presence.apply()
        // With no window left, a menu bar app holding the focus swallows keystrokes
        // until you click something. Hand it back to whatever you were in.
        if !Presence.showsDockIcon, NSApp.isActive { NSApp.hide(nil) }
    }
}

/// The size of Ata's own window.
enum MainWindow {
    static let minWidth: CGFloat = 360
    static let minHeight: CGFloat = 480

    /// As tall as is useful, clear of the screen's edges on a small display.
    static func opening(screenHeight: CGFloat) -> NSSize {
        NSSize(width: 420, height: min(740, max(minHeight, screenHeight - 48)))
    }
}
