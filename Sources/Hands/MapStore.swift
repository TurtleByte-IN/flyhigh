import Clocks
import Commands
import CoreGraphics

/// What one walk of an app found for one element. `Key` identifies the same element across
/// walks: the accessibility element itself in the live map, anything hashable in tests.
struct ScannedElement<Key: Hashable> {
    var key: Key
    var role: String
    var name: String
    var frame: CGRect
    var isSecure = false
    var isDisabled = false
    var isFocused = false
    var layer = MapLayer.focusedWindow
    /// The part of the app this element opens, when it sits in the app's list of pages.
    var opensPart: String?
}

/// The elements of the live map and their ids. Keeps an element's id for as long as walks keep
/// finding it, and notes when each one last changed. No accessibility call is made here.
struct MapStore<Key: Hashable> {
    private var elements: [Key: MapElement] = [:]
    private var keys: [ElementID: Key] = [:]
    private var removals: [MapSnapshot.Removal] = []
    private var nextID: UInt32
    private(set) var version: UInt64
    /// When this app began to be mapped. Everything on screen counts as changed then.
    let since: Instant
    var app: MappedApp?
    var isPartial = false
    /// Which part of the app is showing. Not known until a walk has told.
    private(set) var part = ShowingPart.unknown

    /// How long a disappearance is remembered. Longer than any frame a command can be tied to
    /// stays in flight.
    static var removalMemoryMilliseconds: Double { 10_000 }

    init(firstID: UInt32 = 1, firstVersion: UInt64 = 0, since: Instant = Instant(nanoseconds: 0)) {
        version = firstVersion
        self.since = since
        nextID = firstID
    }

    /// The id the next new element gets. A store for another app carries on from here, so an id
    /// is never used twice in one session.
    var upcomingID: UInt32 { nextID }

    func key(for id: ElementID) -> Key? { keys[id] }
    func element(for key: Key) -> MapElement? { elements[key] }

    /// Replaces the map with what a full walk found.
    mutating func replaceAll(_ scanned: [ScannedElement<Key>], at now: Instant) {
        var found: [Key: MapElement] = [:]
        found.reserveCapacity(scanned.count)
        var changed = scanned.count != elements.count
        for item in scanned where found[item.key] == nil {
            let merged = merge(item, into: elements[item.key], at: now)
            if merged != elements[item.key] { changed = true }
            found[item.key] = merged
        }
        for (key, old) in elements where found[key] == nil {
            forget(key, old, at: now)
            changed = true
        }
        elements = found
        prune(at: now)
        if changed { version += 1 }
    }

    /// Updates one element a walk already knows. Returns `false` for an unknown one.
    @discardableResult
    mutating func update(_ item: ScannedElement<Key>, at now: Instant) -> Bool {
        guard let old = elements[item.key] else { return false }
        // One element read again does not know where it sits: what it opens is the walk's to say.
        var item = item
        item.opensPart = old.opensPart
        let merged = merge(item, into: old, at: now)
        if merged != old {
            elements[item.key] = merged
            version += 1
        }
        return true
    }

    mutating func remove(_ key: Key, at now: Instant) {
        guard let old = elements.removeValue(forKey: key) else { return }
        forget(key, old, at: now)
        version += 1
    }

    mutating func setPart(_ showing: ShowingPart) {
        guard showing != part else { return }
        part = showing
        version += 1
    }

    /// Moves the focus mark. `nil`, or a key the map does not hold, leaves nothing focused.
    mutating func setFocused(_ key: Key?) {
        var changed = false
        for (existing, element) in elements where element.isFocused != (existing == key) {
            elements[existing]?.isFocused = existing == key
            changed = true
        }
        if changed { version += 1 }
    }

    func snapshot() -> MapSnapshot {
        let ordered = elements.values.sorted {
            if $0.layer != $1.layer { return $0.layer < $1.layer }
            if abs($0.frame.minY - $1.frame.minY) > 4 { return $0.frame.minY < $1.frame.minY }
            if $0.frame.minX != $1.frame.minX { return $0.frame.minX < $1.frame.minX }
            return $0.id.rawValue < $1.id.rawValue
        }
        return MapSnapshot(
            app: app, elements: ordered, version: version, isPartial: isPartial, part: part, removals: removals,
            since: since
        )
    }

    private mutating func merge(_ item: ScannedElement<Key>, into old: MapElement?, at now: Instant) -> MapElement {
        var element: MapElement
        if let old {
            element = old
        } else {
            let id = ElementID(rawValue: nextID)
            nextID += 1
            keys[id] = item.key
            element = MapElement(
                id: id, role: item.role, name: item.name, frame: item.frame, isSecure: item.isSecure,
                isDisabled: item.isDisabled, isFocused: item.isFocused, changedAt: now, layer: item.layer,
                opensPart: item.opensPart
            )
            return element
        }
        let before = element
        element.role = item.role
        element.name = item.name
        element.isSecure = item.isSecure
        element.isDisabled = item.isDisabled
        if !element.frame.isClose(to: item.frame) {
            // The old place changed too: something else may be there now.
            removals.append(MapSnapshot.Removal(frame: element.frame, at: now))
            element.frame = item.frame
        }
        if !element.looksLike(before) { element.changedAt = now }
        element.isFocused = item.isFocused
        element.layer = item.layer
        element.opensPart = item.opensPart
        return element
    }

    private mutating func forget(_ key: Key, _ element: MapElement, at now: Instant) {
        keys[element.id] = nil
        removals.append(MapSnapshot.Removal(frame: element.frame, at: now))
    }

    private mutating func prune(at now: Instant) {
        removals.removeAll { now.milliseconds(since: $0.at) > Self.removalMemoryMilliseconds }
    }
}
