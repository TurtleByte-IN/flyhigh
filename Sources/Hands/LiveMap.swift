import AppKit
import ApplicationServices
import Clocks
import Commands
import Synchronization

/// The live map: what can be acted on in the front app, kept current as the app changes.
///
/// The app's accessibility tree is walked once when the app comes forward. After that the map
/// follows the app's accessibility notifications: a focus or title change touches one element,
/// and a change of structure (a window, a sheet, a menu, a scroll) schedules one walk for a
/// burst of notifications. Nothing is walked per frame. All of it runs on a thread of the
/// map's own, and every call to the other app gives up after `messagingTimeoutSeconds`.
public final class LiveMap: @unchecked Sendable {
    // @unchecked: everything below `published` is touched only on `thread`.

    public struct Statistics: Sendable, Equatable {
        /// Full walks of the app.
        public var builds = 0
        public var lastBuildMilliseconds = 0.0
        /// Accessibility elements the last walk read.
        public var lastBuildVisited = 0
        /// Changes taken from a notification without a walk.
        public var updates = 0
        public var lastUpdateMilliseconds = 0.0
        public var notifications = 0
    }

    /// How long a call to another app may take. Left at the system's own value, a call to an
    /// app that has hung took 1.5 seconds on macOS 27.2, and a walk makes many calls.
    public static let messagingTimeoutSeconds: Float = 0.25

    private struct Published {
        var snapshot = MapSnapshot.empty
        var handles: [ElementID: AXElement] = [:]
        var ids: [AXElement: ElementID] = [:]
        var statistics = Statistics()
    }

    private let published = Mutex(Published())
    private let thread = RunLoopThread(name: "in.turtlebyte.flyhigh.hands.map")
    private let changes: AsyncStream<MapSnapshot>.Continuation

    /// The map after each change. Only the newest is kept for a reader that falls behind.
    public let updates: AsyncStream<MapSnapshot>

    private var store = MapStore<AXElement>(since: .now)
    private var application: AXElement?
    private var observer: AXObserver?
    private var openMenus: [AXElement] = []
    /// The next walk is the first of this app: menus open already must be looked for, since no
    /// notification of them will come.
    private var looksForOpenMenus = false
    private var walkScheduled = false
    private var generation = 0
    private var counts = Statistics()
    private var workspaceObserver: (any NSObjectProtocol)?

    public init() {
        (updates, changes) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
        AXElement.setMessagingTimeout(seconds: Self.messagingTimeoutSeconds)
    }

    deinit {
        if let workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver)
        }
        // The observer's callback holds this object unretained: take the observer off the
        // thread, on the thread, so no callback is running or can start once this returns.
        if let observer {
            nonisolated(unsafe) let source = AXObserverGetRunLoopSource(observer)
            let thread = thread
            thread.sync { thread.remove(source) }
        }
        changes.finish()
        thread.stop()
    }

    // MARK: - What to map

    /// Maps whichever app is in front, and follows the user from app to app. FlyHigh's own
    /// windows never count as the front app.
    public func followFrontApp() {
        guard workspaceObserver == nil else { return }
        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: nil
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            else { return }
            self?.follow(app)
        }
        if let front = NSWorkspace.shared.frontmostApplication {
            follow(front)
        }
    }

    /// Maps one app, in front or not.
    public func follow(processIdentifier: pid_t) {
        let app = NSRunningApplication(processIdentifier: processIdentifier)
        let described = MappedApp(
            processIdentifier: processIdentifier, bundleIdentifier: app?.bundleIdentifier, name: app?.localizedName
        )
        thread.perform { [weak self] in self?.attach(described) }
    }

    private func follow(_ app: NSRunningApplication) {
        guard app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        follow(processIdentifier: app.processIdentifier)
    }

    public func stop() {
        if let workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver)
            self.workspaceObserver = nil
        }
        thread.sync { [self] in detach() }
    }

    // MARK: - Reading

    public var snapshot: MapSnapshot {
        published.withLock { $0.snapshot }
    }

    public var statistics: Statistics {
        published.withLock { $0.statistics }
    }

    /// Which part of the mapped app is showing, read from the app now and not from the last
    /// walk: for the moment just before an action is judged. `unknown` while no app is mapped.
    public func showingPartNow() -> ShowingPart {
        guard let app = snapshot.app else { return .unknown }
        return AppParts.showing(processIdentifier: app.processIdentifier, bundleIdentifier: app.bundleIdentifier)
    }

    /// Walks the app now and returns the map after it. For a moment when no notification can
    /// be trusted to have arrived; the map does not need it to stay current.
    public func refreshed() async -> MapSnapshot {
        await withCheckedContinuation { continuation in
            thread.perform { [self] in
                walk()
                continuation.resume(returning: snapshot)
            }
        }
    }

    /// Tells the map that something it gets no notification for has changed what is on screen.
    public func invalidate() {
        thread.perform { [weak self] in self?.scheduleWalk() }
    }

    // MARK: - For the command runner

    /// The element with this id as it is right now, read from the app, with its handle. `nil`
    /// when it is gone. An app that is busy is asked three times before this gives up.
    func current(_ id: ElementID) throws(AXWalker.NoAnswer) -> (element: MapElement, handle: AXElement)? {
        let (known, handle) = published.withLock { ($0.snapshot.element(id), $0.handles[id]) }
        guard let known, let handle else { return nil }
        var answer: ScannedElement<AXElement>?
        var answered = false
        for _ in 0..<3 where !answered {
            do {
                answer = try AXWalker.read(
                    handle, layer: known.layer, focused: known.isFocused ? handle : nil, knownName: known.name
                )
                answered = true
            } catch {}
        }
        guard answered else { throw AXWalker.NoAnswer() }
        guard let read = answer else {
            thread.perform { [weak self] in self?.forget(handle) }
            return nil
        }
        var element = known
        element.role = read.role
        element.name = read.name
        element.frame = read.frame
        element.isSecure = read.isSecure
        element.isDisabled = read.isDisabled
        if !element.looksLike(known) {
            thread.perform { [weak self] in self?.reread(handle) }
        }
        return (element, handle)
    }

    /// The map element on top at a screen point, when that point really shows the mapped app:
    /// another app's window over it gives `nil`.
    func element(atScreenPoint point: CGPoint) -> (element: MapElement, handle: AXElement)? {
        guard let pid = snapshot.app?.processIdentifier, var hit = AXElement.atScreenPoint(point),
              hit.processIdentifier == pid else { return nil }
        // The hit is the deepest element, often the text inside a button.
        for _ in 0..<6 {
            let found = published.withLock { state -> (MapElement, AXElement)? in
                guard let id = state.ids[hit], let element = state.snapshot.element(id) else { return nil }
                return (element, hit)
            }
            if let found { return found }
            guard let parent = hit.element(kAXParentAttribute) else { return nil }
            hit = parent
        }
        return nil
    }

    // MARK: - On the map's thread

    private static let notifications = [
        kAXFocusedUIElementChangedNotification, kAXFocusedWindowChangedNotification,
        kAXMainWindowChangedNotification, kAXWindowCreatedNotification, kAXWindowMovedNotification,
        kAXWindowResizedNotification, kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification,
        kAXUIElementDestroyedNotification, kAXCreatedNotification, kAXLayoutChangedNotification,
        kAXSheetCreatedNotification, kAXDrawerCreatedNotification, kAXMenuOpenedNotification,
        kAXMenuClosedNotification, kAXTitleChangedNotification, kAXValueChangedNotification,
        kAXMovedNotification, kAXResizedNotification, kAXRowCountChangedNotification,
        kAXRowExpandedNotification, kAXRowCollapsedNotification, kAXApplicationHiddenNotification,
        kAXApplicationShownNotification, kAXSelectedRowsChangedNotification,
        kAXSelectedChildrenChangedNotification,
    ]

    private func attach(_ app: MappedApp) {
        guard app.processIdentifier != store.app?.processIdentifier || application == nil else { return }
        detach()
        let element = AXElement.application(app.processIdentifier)
        application = element
        // Electron apps build their accessibility tree only when asked to, with this attribute
        // (https://www.electronjs.org/docs/latest/tutorial/accessibility). Other apps ignore it.
        _ = element.set("AXManualAccessibility", to: kCFBooleanTrue)

        var created: AXObserver?
        let callback: AXObserverCallback = { _, element, notification, context in
            guard let context else { return }
            Unmanaged<LiveMap>.fromOpaque(context).takeUnretainedValue()
                .received(notification as String, from: AXElement(element))
        }
        if AXObserverCreate(app.processIdentifier, callback, &created) == .success, let created {
            let context = Unmanaged.passUnretained(self).toOpaque()
            for notification in Self.notifications {
                AXObserverAddNotification(created, element.raw, notification as CFString, context)
            }
            thread.add(AXObserverGetRunLoopSource(created))
            observer = created
        }

        // Ids carry on, so one is never used twice; everything on screen counts as changed now.
        store = MapStore(firstID: store.upcomingID, firstVersion: store.version + 1, since: .now)
        store.app = app
        looksForOpenMenus = true
        walk()
    }

    private func detach() {
        generation += 1
        if let observer {
            thread.remove(AXObserverGetRunLoopSource(observer))
        }
        observer = nil
        application = nil
        openMenus = []
        walkScheduled = false
    }

    private func received(_ notification: String, from element: AXElement) {
        let began = Instant.now
        counts.notifications += 1
        switch notification {
        case kAXFocusedUIElementChangedNotification:
            store.setFocused(element)
            if store.element(for: element) == nil { scheduleWalk() }
            noteUpdate(since: began)

        case kAXTitleChangedNotification:
            if store.element(for: element) != nil {
                reread(element)
                noteUpdate(since: began)
            }

        case kAXMovedNotification, kAXResizedNotification:
            if store.element(for: element) != nil {
                reread(element)
                noteUpdate(since: began)
            } else {
                scheduleWalk()
            }

        case kAXValueChangedNotification:
            // A field's text is not on the map. A scroll bar's value changing means everything
            // in its scroll area has moved, and apps post nothing else for a scroll.
            if store.element(for: element) == nil, element.string(kAXRoleAttribute) == kAXScrollBarRole {
                scheduleWalk()
            }

        case kAXUIElementDestroyedNotification:
            openMenus.removeAll { $0 == element }
            forget(element)
            scheduleWalk()

        case kAXMenuOpenedNotification:
            if !openMenus.contains(element) { openMenus.append(element) }
            scheduleWalk()

        case kAXMenuClosedNotification:
            openMenus.removeAll { $0 == element }
            scheduleWalk()

        default:
            scheduleWalk()
        }
    }

    private func noteUpdate(since began: Instant) {
        counts.updates += 1
        counts.lastUpdateMilliseconds = Instant.now.milliseconds(since: began)
        publish()
    }

    private func reread(_ element: AXElement) {
        guard let known = store.element(for: element) else { return }
        let read: ScannedElement<AXElement>?
        do {
            read = try AXWalker.read(
                element, layer: known.layer, focused: known.isFocused ? element : nil, knownName: known.name
            )
        } catch {
            // An app too busy to answer has not said the element is gone; the next
            // notification or walk will tell.
            return
        }
        if let read {
            store.update(read, at: .now)
        } else {
            store.remove(element, at: .now)
        }
        publish()
    }

    private func forget(_ element: AXElement) {
        store.remove(element, at: .now)
        publish()
    }

    /// One walk for a burst of notifications. An app that is slow to walk is walked less often.
    private func scheduleWalk() {
        guard !walkScheduled, application != nil else { return }
        walkScheduled = true
        let expected = generation
        let delay = min(0.5, max(0.015, 2 * counts.lastBuildMilliseconds / 1000))
        thread.schedule(after: delay) { [weak self] in
            guard let self, generation == expected else { return }
            walk()
        }
    }

    private func walk() {
        walkScheduled = false
        guard let application else { return }
        let began = Instant.now
        let layout = PartLayout.layout(for: store.app?.bundleIdentifier)
        var walker = AXWalker()
        walker.partLayout = layout
        let result = walker.walk(application: application, openMenus: openMenus, findOpenMenus: looksForOpenMenus)
        let now = Instant.now
        if result.unresponsive {
            // Keep what was known, say it may be out of date, and ask again in a while.
            // The part showing is not kept: an app that does not answer has not said that it
            // still shows what it showed.
            store.isPartial = true
            if layout != nil { store.setPart(.unknown) }
            let expected = generation
            thread.schedule(after: 1) { [weak self] in
                guard let self, generation == expected else { return }
                scheduleWalk()
            }
        } else {
            looksForOpenMenus = false
            openMenus += result.menusFoundOpen
            store.isPartial = result.isPartial
            store.replaceAll(result.elements, at: now)
            store.setPart(layout.map { AppParts.showing(in: application, layout: $0) } ?? .wholeApp)
        }
        counts.builds += 1
        counts.lastBuildMilliseconds = now.milliseconds(since: began)
        counts.lastBuildVisited = result.visited
        publish()
    }

    private func publish() {
        let snapshot = store.snapshot()
        var handles: [ElementID: AXElement] = [:]
        var ids: [AXElement: ElementID] = [:]
        handles.reserveCapacity(snapshot.elements.count)
        ids.reserveCapacity(snapshot.elements.count)
        for element in snapshot.elements {
            guard let handle = store.key(for: element.id) else { continue }
            handles[element.id] = handle
            ids[handle] = element.id
        }
        let statistics = counts
        let changed = published.withLock { state in
            let changed = state.snapshot.version != snapshot.version || state.snapshot.isPartial != snapshot.isPartial
                || state.snapshot.app != snapshot.app
            state = Published(snapshot: snapshot, handles: handles, ids: ids, statistics: statistics)
            return changed
        }
        if changed { changes.yield(snapshot) }
    }
}
