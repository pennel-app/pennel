import AppKit
import ApplicationServices
import Darwin

/// The part of an accessibility element the participant reader needs, so the parser can run on fixtures.
protocol ParticipantNode {
    var role: String { get }
    var subrole: String { get }
    var label: String { get }
    var text: String { get }
    var domClasses: [String] { get }
    var identifier: String { get }
    var domIdentifier: String { get }
    var selected: Bool { get }
    var checked: Bool? { get }
    var modal: Bool? { get }
    var size: CGSize? { get }
    var children: [Self] { get }
    var childrenReadable: Bool { get }
}

extension ParticipantNode {
    var subrole: String { "" }
    var identifier: String { "" }
    var domIdentifier: String { "" }
    var selected: Bool { false }
    var checked: Bool? { nil }
    var modal: Bool? { nil }
    var size: CGSize? { nil }
    var childrenReadable: Bool { true }
}

enum TeamsCallWindowKind: Equatable {
    case call, prejoin, postcall, other, unreadable
}

struct TeamsProcessIdentity: Equatable {
    let pid: pid_t
    let startedSeconds: UInt64
    let startedMicroseconds: UInt64
    let executablePath: String

    static func read(_ pid: pid_t) -> Self? {
        guard pid > 0 else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
              info.pbi_pid == UInt32(pid), info.pbi_status != SZOMB else { return nil }
        // libproc's PROC_PIDPATHINFO_MAXSIZE is 4*MAXPATHLEN; that compound macro is not imported by Swift.
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = path.withUnsafeMutableBufferPointer { proc_pidpath(pid, $0.baseAddress, UInt32($0.count)) }
        guard length > 0 else { return nil }
        return Self(pid: pid, startedSeconds: info.pbi_start_tvsec, startedMicroseconds: info.pbi_start_tvusec,
                    executablePath: String(cString: path))
    }
}

struct TeamsCallWindowState {
    var kind: TeamsCallWindowKind
    var focused = false
    var minimized = false
    var visible = true
    var bound = false
}

struct TeamsEndTransitionBudget {
    let deadline: TimeInterval

    init(startedAt: TimeInterval) { deadline = startedAt + 2 }
    func isOpen(at uptime: TimeInterval) -> Bool { uptime.isFinite && deadline.isFinite && uptime < deadline }
}

enum TeamsEndTransitionDecision: Equatable { case wait, cleanEnd, invalidate }

/// What a readable window means for a binding kept through a pause.
enum TeamsBindingResume: Equatable {
    /// The same process and window: continue the call under its existing identity.
    case resume
    /// The same window without call controls yet: stay paused.
    case wait
    /// Anything else gets a new identity, which ends the recording's evidence as a changed call.
    case replace
}

struct MeetingSpeakerSnapshot: Equatable {
    /// False when no participant tile was readable, e.g. the window is minimized or not a meeting.
    var available: Bool
    var participants: [String]
    var speaking: [String]
    var processId: UInt32? = nil
    var processStartedAtMs: UInt64? = nil
    /// Opaque identity of one visible meeting window in one process lifetime.
    var windowId: String? = nil
    var unavailableReason: String? = nil
    var duplicateNames = false
    /// Display names shown for more than one person, in first-seen form.
    var duplicateDisplayNames: [String] = []
    var callEnded = false
    var callActive = false
}

/// Reads participant tiles from the Microsoft Teams desktop app (verified against Teams 26289 on macOS).
///
/// A tile is a menu item or image whose accessible label starts with the participant's display name,
/// followed by comma-separated state. The tile's own text element holds the full display name, which
/// matters for "Last, First" names. Teams marks the speaking outline with the `vdi-frame-occlusion`
/// class on a direct child group of the tile; every other class on it is a generated style hash.
enum TeamsParticipantParser {
    static let speakingClass = "vdi-frame-occlusion"
    /// The local user's tile; their speech is already on the microphone track.
    static let selfLabelPrefixes = ["myself video", "mijn video", "mijzelf video", "eigen video"]
    private static let tileRoles: Set<String> = ["AXMenuItem", "AXImage"]
    private static let leafRoles: Set<String> = ["AXStaticText", "AXButton", "AXTextField", "AXTextArea", "AXLink"]
    private static let maxDepth = 48

    /// Classifies call state without reading text values or collecting another window's roster.
    static func callWindowKind<Node: ParticipantNode>(_ root: Node) -> TeamsCallWindowKind {
        let (nodes, complete) = windowNodes(root)
        let controls = nativeControls(nodes)
        if complete && controls.live { return .call }
        let hasRemote = nodes.contains { node in
            tileRoles.contains(node.role) && hasTileState(node)
                && !selfLabelPrefixes.contains(where: { node.label.lowercased().hasPrefix($0) })
        }
        if complete && controls.prejoin && !hasRemote { return .prejoin }
        if complete && controls.postcall && !hasRemote { return .postcall }
        if hasRemote || (!controls.join && nodes.contains { node in
            tileRoles.contains(node.role) && selfLabelPrefixes.contains(where: { node.label.lowercased().hasPrefix($0) })
        }) { return .call }
        if complete && !controls.anyCallControl && (nodes.contains(where: isMainNavigation) || isWindowSharingButton(root)) { return .other }
        return .unreadable
    }

    private static func windowNodes<Node: ParticipantNode>(_ root: Node) -> ([Node], Bool) {
        var remaining = 4_096
        var complete = true
        var nodes: [Node] = []
        func collect(_ node: Node, depth: Int) {
            guard remaining > 0, depth < maxDepth, !node.role.isEmpty else { complete = false; return }
            remaining -= 1
            nodes.append(node)
            if leafRoles.contains(node.role) { return }
            let children = node.children
            guard node.childrenReadable else { complete = false; return }
            for child in children { collect(child, depth: depth + 1) }
        }
        collect(root, depth: 0)
        return (nodes, complete)
    }

    private struct NativeControls {
        var meeting = false
        var calling = false
        var hangup = false
        var join = false
        var cancel = false
        var postcall = false
        var live: Bool { meeting && calling && hangup }
        var prejoin: Bool { join && cancel && !meeting && !calling && !hangup }
        var anyCallControl: Bool { meeting || calling || hangup || join || postcall }
    }

    private static func nativeControls<Node: ParticipantNode>(_ nodes: [Node]) -> NativeControls {
        var result = NativeControls()
        for node in nodes {
            if node.role == "AXToolbar", node.domIdentifier == "horizontalMiddleEnd", node.label == "Meeting controls" {
                let (controls, complete) = windowNodes(node)
                let required: Set<String> = ["chat-button", "roster-button", "video-button", "microphone-button", "share-button"]
                result.meeting = complete && required.isSubset(of: Set(controls.filter { $0.role == "AXButton" }.map(\.domIdentifier)))
            }
            if node.role == "AXGroup", node.domIdentifier == "horizontalEnd", node.label == "Calling controls" {
                let (controls, complete) = windowNodes(node)
                result.calling = complete && controls.contains { $0.role == "AXButton" && $0.domIdentifier == "hangup-button" && $0.label == "Leave" }
            }
            if node.role == "AXButton", node.domIdentifier == "hangup-button", node.label == "Leave" { result.hangup = true }
            if node.role == "AXButton", node.domIdentifier == "prejoin-join-button", node.label == "Join now" { result.join = true }
        }
        // Only a native prejoin anchor permits examining its fixed Cancel control; no chat values
        // or participant tile labels are needed by the call detector's static-control check.
        if result.join && !result.hangup { result.cancel = nodes.contains { $0.role == "AXButton" && $0.label == "Cancel" } }
        if !result.meeting && !result.calling && !result.hangup && !result.join {
            result.postcall = nodes.contains(where: retainedPostcallPanel)
        }
        return result
    }

    private static func retainedPostcallPanel<Node: ParticipantNode>(_ node: Node) -> Bool {
        guard node.role == "AXGroup", node.domClasses.contains("fui-Flex"), node.childrenReadable,
              node.children.map(\.role) == ["AXGroup", "AXGroup", "AXButton", "AXButton", "AXLink", "AXButton"]
        else { return false }
        let children = node.children
        let title = children[0]
        guard title.domIdentifier == "customChatPMVTitle", title.childrenReadable,
              title.children.map(\.role) == ["AXStaticText", "AXStaticText"],
              title.children.map(\.text) == ["Stay connected after your meeting", "Chat with everyone or pick specific people"]
        else { return false }
        let card = children[1]
        guard card.domClasses.contains("fui-Card"), card.childrenReadable,
              card.children.map(\.role) == ["AXGroup", "AXCheckBox", "AXSplitter", "AXButton"],
              card.children[0].domIdentifier == "everyoneListItemText",
              card.children[1].domClasses.contains("fui-Checkbox__input"),
              children[2].label == "Dismiss", children[2].domClasses.contains("fui-Button"),
              children[3].label == "Rejoin the call", children[3].domClasses.contains("fui-Link"),
              children[4].label == "Need help?", children[4].domClasses.contains("fui-Link"),
              children[5].label == "Report a problem", children[5].domClasses.contains("fui-Link")
        else { return false }
        return true
    }

    private static func soloStage<Node: ParticipantNode>(_ nodes: [Node]) -> Bool {
        nodes.contains { node in
            guard node.role == "AXGroup", node.childrenReadable, node.children.count == 3,
                  node.children.allSatisfy({ $0.role == "AXGroup" }), node.label == "Shared content view"
            else { return false }
            let (stage, complete) = windowNodes(node)
            guard complete, stage.allSatisfy({ ["AXGroup", "AXStaticText", "AXImage"].contains($0.role) }) else { return false }
            let text = stage.filter { $0.role == "AXStaticText" }.map(\.text).filter { !$0.isEmpty }
            return text == ["Invite people to join you"]
        }
    }

    private static func knownSoloCall<Node: ParticipantNode>(_ root: Node) -> Bool {
        let (nodes, complete) = windowNodes(root)
        return complete && nativeControls(nodes).live && soloStage(nodes)
    }

    static func hasNativeCallControls<Node: ParticipantNode>(_ root: Node) -> Bool {
        let (nodes, complete) = windowNodes(root)
        return complete && nativeControls(nodes).live
    }

    /// Reconciliation of a previously bound call reads fixed native controls only, never roster
    /// labels or text that could reinstate live naming authority after an unproved transition.
    static func endTransitionKind<Node: ParticipantNode>(_ root: Node) -> TeamsCallWindowKind {
        let (nodes, complete) = windowNodes(root)
        guard complete else { return .unreadable }
        let controls = nativeControls(nodes)
        if controls.live { return .call }
        if controls.prejoin { return .prejoin }
        if controls.postcall { return .postcall }
        if !controls.anyCallControl && (nodes.contains(where: isMainNavigation) || isWindowSharingButton(root)) { return .other }
        return .unreadable
    }

    /// Names-free eligibility override: a known prejoin is not an active call. Unknown layouts keep
    /// the existing Core Audio detector behavior instead of guessing from missing controls.
    static func callEligibility<Node: ParticipantNode>(_ roots: [Node]) -> Bool? {
        var prejoin = false
        for root in roots {
            let (nodes, complete) = windowNodes(root)
            guard complete else { return nil }
            let controls = nativeControls(nodes)
            if controls.live { return true }
            if controls.prejoin || controls.postcall { prejoin = true; continue }
            if !controls.anyCallControl && (nodes.contains(where: isMainNavigation) || isWindowSharingButton(root)) { continue }
            return nil
        }
        return prejoin ? false : nil
    }

    private static func isWindowSharingButton<Node: ParticipantNode>(_ node: Node) -> Bool {
        // macOS 27.0.1 / Teams 26289 exposes its native sharing-session titlebar button as a
        // separate top-level AXDialog. Only the measured, content-free leaf surface is excluded.
        guard node.role == "AXWindow", node.subrole == "AXDialog", node.modal == false,
              node.size == CGSize(width: 66, height: 20), node.childrenReadable, node.children.count == 1,
              let button = node.children.first, button.role == "AXButton", button.label == "WindowSharingSessionButton",
              button.childrenReadable, button.children.isEmpty, node.label == "Window"
        else { return false }
        return true
    }

    private static func isMainNavigation<Node: ParticipantNode>(_ node: Node) -> Bool {
        if isPersonalNavigation(node) { return true }
        guard ["AXTabGroup", "AXToolbar", "AXGroup"].contains(node.role), node.identifier == "app-bar" else { return false }
        let controls = node.children.filter { ["AXTab", "AXRadioButton", "AXButton"].contains($0.role) }
        let required: Set<String> = ["activity-button", "chat-button", "calendar-button"]
        let shown = Set(controls.map(\.identifier))
        return node.childrenReadable && required.isSubset(of: shown)
            && controls.contains { $0.identifier == "chat-button" && $0.selected }
    }

    private static func isPersonalNavigation<Node: ParticipantNode>(_ node: Node) -> Bool {
        // Measured Teams personal/free shell: navigation uses labelled group wrappers, empty
        // identifiers and checkbox AXValues. Restrict recognition to the complete static shape.
        let names: Set<String> = ["Chat", "Meet", "People", "Copilot", "Communities", "Calendar", "Activity"]
        guard node.role == "AXGroup", node.childrenReadable,
              node.children.count == names.count
        else { return false }
        // Establish the checkbox-only structure before reading any group labels.
        var controls: [Node] = []
        for wrapper in node.children {
            guard wrapper.role == "AXGroup", wrapper.childrenReadable, wrapper.children.count == 1,
                  let control = wrapper.children.first, control.role == "AXCheckBox", control.checked != nil
            else { return false }
            controls.append(control)
        }
        guard node.label == "Apps" else { return false }
        var shown = Set<String>()
        var checkedCount = 0
        for (wrapper, control) in zip(node.children, controls) {
            guard names.contains(wrapper.label), shown.insert(wrapper.label).inserted,
                  control.label == wrapper.label, let checked = control.checked
            else { return false }
            if checked { checkedCount += 1 }
        }
        return shown == names && checkedCount == 1
    }

    private static func hasVideoState(_ label: String) -> Bool {
        let states: Set<String> = ["video is on", "video is off", "video is ingeschakeld", "video is uitgeschakeld", "video staat aan", "video staat uit", "video is aan", "video is uit"]
        return label.lowercased().components(separatedBy: ", ").dropFirst().contains { states.contains($0) }
    }

    private static func hasTileState<Node: ParticipantNode>(_ node: Node) -> Bool {
        if hasVideoState(node.label) { return true }
        // Personal/free Teams omits video state on camera-off menu items. A context menu alone
        // also appears in chat, so require the measured video-occlusion marker within the tile.
        guard node.role == "AXMenuItem", node.label.hasSuffix(", Context menu is available") else { return false }
        var remaining = 32
        func containsVideoMarker(_ candidate: Node, depth: Int) -> Bool {
            guard remaining > 0, depth <= 3 else { return false }
            remaining -= 1
            if candidate.domClasses.contains("vdi-occlusion") || candidate.domClasses.contains(speakingClass) { return true }
            guard candidate.childrenReadable else { return false }
            return candidate.children.filter { $0.role == "AXGroup" }.contains { containsVideoMarker($0, depth: depth + 1) }
        }
        return containsVideoMarker(node, depth: 0)
    }

    static func snapshot<Node: ParticipantNode>(windows: [Node]) -> MeetingSpeakerSnapshot {
        scan(windows).snapshot
    }

    /// Also returns the elements that directly hold tiles, so later samples can skip the rest of the window.
    static func scan<Node: ParticipantNode>(_ roots: [Node]) -> (snapshot: MeetingSpeakerSnapshot, containers: [Node]) {
        var result = Collected<Node>()
        for root in roots {
            if !result.add(tile(root)) { collect(root, depth: 0, into: &result) }
        }
        let available = !result.participants.isEmpty || roots.contains(where: knownSoloCall)
        let snapshot = MeetingSpeakerSnapshot(available: available, participants: result.participants, speaking: result.speaking,
                                              duplicateNames: result.duplicateNames, duplicateDisplayNames: result.duplicateDisplayNames)
        return (snapshot, result.containers)
    }

    private struct Collected<Node> {
        var participants: [String] = []
        var speaking: [String] = []
        var containers: [Node] = []
        var duplicateNames = false
        var duplicateDisplayNames: [String] = []

        mutating func add(_ tile: (name: String, speaking: Bool)?) -> Bool {
            guard let tile else { return false }
            if let shown = participants.first(where: { $0.caseInsensitiveCompare(tile.name) == .orderedSame }) {
                duplicateNames = true
                if !duplicateDisplayNames.contains(shown) { duplicateDisplayNames.append(shown) }
            } else {
                participants.append(tile.name)
            }
            if tile.speaking, !speaking.contains(tile.name) { speaking.append(tile.name) }
            return true
        }
    }

    private static func collect<Node: ParticipantNode>(_ node: Node, depth: Int, into result: inout Collected<Node>) {
        guard depth < maxDepth, !leafRoles.contains(node.role) else { return }
        var holdsTiles = false
        for child in node.children {
            if result.add(tile(child)) {
                holdsTiles = true
            } else {
                collect(child, depth: depth + 1, into: &result)
            }
        }
        if holdsTiles { result.containers.append(node) }
    }

    static func tile<Node: ParticipantNode>(_ node: Node) -> (name: String, speaking: Bool)? {
        guard tileRoles.contains(node.role) else { return nil }
        let label = node.label
        guard hasTileState(node), !selfLabelPrefixes.contains(where: { label.lowercased().hasPrefix($0) }) else { return nil }
        let shown = firstText(node, depth: 0).flatMap { label.hasPrefix($0) ? $0 : nil }
        let name = (shown ?? label.components(separatedBy: ", ")[0]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        let speaking = node.children.contains { $0.domClasses.contains(speakingClass) }
        return (name, speaking)
    }

    private static func firstText<Node: ParticipantNode>(_ node: Node, depth: Int) -> String? {
        if node.role == "AXStaticText", !node.text.isEmpty { return node.text }
        guard depth < 8 else { return nil }
        for child in node.children {
            if let text = firstText(child, depth: depth + 1) { return text }
        }
        return nil
    }
}

/// Each attribute read is a cross-process call, so values are fetched once and kept for the snapshot.
final class AccessibilityParticipantNode: ParticipantNode {
    let element: AXUIElement

    init(_ element: AXUIElement) { self.element = element }

    private func value(_ attribute: String) -> AnyObject? {
        var value: AnyObject?
        return AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success ? value : nil
    }

    lazy var role: String = value(kAXRoleAttribute) as? String ?? ""
    lazy var subrole: String = value(kAXSubroleAttribute) as? String ?? ""
    lazy var label: String = {
        var values: CFArray?
        let names = [kAXTitleAttribute, kAXDescriptionAttribute] as CFArray
        guard AXUIElementCopyMultipleAttributeValues(element, names, AXCopyMultipleAttributeOptions(), &values) == .success,
              let values = values as? [AnyObject], values.count == 2
        else { return "" }
        let title = values[0] as? String ?? ""
        return title.isEmpty ? values[1] as? String ?? "" : title
    }()
    lazy var identifier: String = value(kAXIdentifierAttribute) as? String ?? ""
    lazy var domIdentifier: String = value("AXDOMIdentifier") as? String ?? ""
    lazy var selected: Bool = value(kAXSelectedAttribute) as? Bool ?? false
    lazy var checked: Bool? = {
        guard role == "AXCheckBox", let state = value(kAXValueAttribute) as? NSNumber,
              state.doubleValue == 0 || state.doubleValue == 1
        else { return nil }
        return state.doubleValue == 1
    }()
    lazy var modal: Bool? = value(kAXModalAttribute) as? Bool
    lazy var size: CGSize? = {
        guard let raw = value(kAXSizeAttribute), CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        var size = CGSize.zero
        guard AXValueGetValue(unsafeBitCast(raw, to: AXValue.self), .cgSize, &size) else { return nil }
        return size
    }()
    lazy var text: String = value(kAXValueAttribute) as? String ?? ""
    lazy var domClasses: [String] = value("AXDOMClassList") as? [String] ?? []
    private lazy var childReading: (nodes: [AccessibilityParticipantNode], readable: Bool) = {
        var value: AnyObject?
        let result = AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value)
        if role == "AXButton", result == .noValue || result == .attributeUnsupported {
            // A native leaf may omit AXChildren. Prove that omission from the complete
            // attribute list; an unavailable read or a declared-but-unreadable child list fails.
            var names: CFArray?
            if AXUIElementCopyAttributeNames(element, &names) == .success,
               let names = names as? [String], !names.contains(kAXChildrenAttribute) { return ([], true) }
        }
        guard result == .success, let children = value as? [AXUIElement] else { return ([], false) }
        return (children.map(AccessibilityParticipantNode.init), true)
    }()
    var children: [AccessibilityParticipantNode] { childReading.nodes }
    var childrenReadable: Bool { childReading.readable }

}

/// Samples the visible participant state of a supported meeting app. Reads only tile names and the
/// speaking outline; no names or content are retained between snapshots.
enum MeetingSpeakerObserver {
    static let teamsBundleId = "com.microsoft.teams2"
    private static let log = Diagnostics("meeting-speakers")
    private static let lock = NSLock()
    private static let readLock = NSLock()
    nonisolated(unsafe) private static var exposedProcesses = Set<String>()
    private static let fullScanInterval: TimeInterval = 10
    private struct ContainerCache {
        let pid: pid_t
        let application: NSRunningApplication
        let processIdentity: TeamsProcessIdentity?
        let processStartedAtMs: UInt64
        let window: AXUIElement
        let windowNumber: UInt32
        let windowId: String
        var containers: [AXUIElement]
        var refreshAfter: Date
        let trustedLifecycle: Bool
        var ended = false
        /// Kept through an unreadable interval without its tiles; see `resumeDecision`.
        var paused = false
    }
    private struct EndTransition {
        let budget: TeamsEndTransitionBudget
        let windowId: String
        let processStartedAtMs: UInt64
        let processIdentity: TeamsProcessIdentity
        let windowNumber: UInt32
    }
    nonisolated(unsafe) private static var containerCache: ContainerCache?

    /// `boundWindowPresent` is nil when the read stopped before the windows could be enumerated.
    private static func unavailable(_ reason: String, boundWindowPresent: Bool? = false) -> MeetingSpeakerSnapshot {
        lock.withLock {
            if pauseKeepsBinding(reason, boundWindowPresent: boundWindowPresent), var paused = containerCache, !paused.ended {
                // Only the call identity survives the pause. Tiles read before it are never reused.
                paused.containers = []
                paused.refreshAfter = .distantPast
                paused.paused = true
                containerCache = paused
            } else {
                // A later readable window must establish a fresh association rather than reuse stale tiles.
                containerCache = nil
            }
        }
        return MeetingSpeakerSnapshot(available: false, participants: [], speaking: [], unavailableReason: reason)
    }

    /// Reads that say nothing about the bound call itself keep its identity, so the same window can
    /// resume it. Permission, process and call changes, and a bound window that is gone, never do.
    static func pauseKeepsBinding(_ reason: String, boundWindowPresent: Bool?) -> Bool {
        switch reason {
        case "window_hidden", "window_unavailable", "window_not_visible": return boundWindowPresent != false
        case "ambiguous_call", "layout_unavailable": return boundWindowPresent == true
        default: return false
        }
    }

    /// `sameProcess` covers the pid, process start time and kernel identity of the bound call.
    static func resumeDecision(paused: Bool, sameProcess: Bool, sameWindow: Bool, sameWindowNumber: Bool,
                               callControls: Bool) -> TeamsBindingResume {
        guard sameProcess, sameWindow, sameWindowNumber else { return .replace }
        return !paused || callControls ? .resume : .wait
    }

    static func snapshot(appId: String) -> MeetingSpeakerSnapshot {
        readLock.withLock { autoreleasepool { snapshotInsidePool(appId: appId) } }
    }

    private static func snapshotInsidePool(appId: String, transition: EndTransition? = nil) -> MeetingSpeakerSnapshot {
        guard appId == teamsBundleId else { return unavailable("unsupported") }
        guard AXIsProcessTrusted() else { return unavailable("permission_denied") }
        let cached = lock.withLock { containerCache }
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: appId)
        let registered = apps.count == 1 ? apps.first : nil
        let launched = registered?.launchDate
        let registeredPID = registered?.processIdentifier
        let currentIdentity = (registeredPID ?? cached?.pid).flatMap(TeamsProcessIdentity.read)
        let app: NSRunningApplication
        let pid: pid_t
        let processStartedAtMs: UInt64
        let lookupTransient: Bool
        if let registered, let launched, registered.processIdentifier > 0 {
            app = registered
            pid = registered.processIdentifier
            processStartedAtMs = UInt64(max(0, launched.timeIntervalSince1970 * 1_000))
            lookupTransient = false
        } else if let cached,
                  canUseCachedProcess(registrations: apps.count, registeredPID: registeredPID, launchDateAvailable: launched != nil,
                                      cached: cached.processIdentity, current: currentIdentity, terminated: cached.application.isTerminated) {
            app = cached.application
            pid = cached.pid
            processStartedAtMs = cached.processStartedAtMs
            lookupTransient = true
            log.notice("app lookup transient: registrations=\(apps.count), registered_pid_present=\(registeredPID != nil), launch_present=\(launched != nil), cached_kernel_matches=true")
        } else {
            log.notice("app lookup unavailable: registrations=\(apps.count), registered_pid_positive=\((registeredPID ?? 0) > 0), launch_present=\(launched != nil), cached_identity_present=\(cached?.processIdentity != nil), cached_kernel_matches=\(cached?.processIdentity != nil && cached?.processIdentity == currentIdentity)")
            return unavailable(apps.count > 1 ? "ambiguous_process" : "app_unavailable")
        }
        guard !app.isTerminated else { return unavailable("app_unavailable") }
        guard !app.isHidden else { return unavailable("window_hidden", boundWindowPresent: nil) }
        let bound = cached.flatMap { cache -> ContainerCache? in
            guard cache.pid == pid, cache.processStartedAtMs == processStartedAtMs,
                  cache.processIdentity == nil || currentIdentity == nil || cache.processIdentity == currentIdentity else { return nil }
            return cache
        }
        if let transition {
            guard transition.budget.isOpen(at: ProcessInfo.processInfo.systemUptime) else { return unavailable("ambiguous_call") }
            guard bound?.windowId == transition.windowId,
                  processStartedAtMs == transition.processStartedAtMs,
                  bound?.processIdentity == transition.processIdentity,
                  currentIdentity == transition.processIdentity else { return unavailable("call_changed") }
        }
        let root = AXUIElementCreateApplication(pid)
        exposeWebContent(root, processKey: "\(pid):\(processStartedAtMs)")

        // Selecting one focused window avoids combining tiles from separate calls or a compact view.
        var focusedValue: AnyObject?
        guard AXUIElementCopyAttributeValue(root, kAXFocusedWindowAttribute as CFString, &focusedValue) == .success,
              let focusedValue, CFGetTypeID(focusedValue) == AXUIElementGetTypeID()
        else { return unavailable("window_unavailable", boundWindowPresent: transition == nil ? nil : false) }
        let window = unsafeBitCast(focusedValue, to: AXUIElement.self)
        var minimizedValue: AnyObject?
        guard AXUIElementCopyAttributeValue(window, kAXMinimizedAttribute as CFString, &minimizedValue) == .success,
              let minimized = minimizedValue as? Bool, !minimized
        else { return unavailable("window_hidden", boundWindowPresent: transition == nil ? nil : false) }
        guard let bounds = windowBounds(window),
              let descriptions = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]],
              let windowNumber = visibleWindowNumber(pid: pid, bounds: bounds, windows: descriptions)
        else { return unavailable("window_not_visible", boundWindowPresent: transition == nil ? nil : false) }

        // Global system audio can contain a second call in this same process. Enumerate every
        // top-level window, including covered/minimized ones, before accepting the focused call.
        var windowsValue: AnyObject?
        guard AXUIElementCopyAttributeValue(root, kAXWindowsAttribute as CFString, &windowsValue) == .success,
              let windows = windowsValue as? [AXUIElement], !windows.isEmpty,
              windows.contains(where: { CFEqual($0, window) })
        else { return unavailable("ambiguous_call") }
        let nodes = windows.map(AccessibilityParticipantNode.init)
        let states = zip(windows, nodes).map { candidate, node in
            var minimizedValue: AnyObject?
            let readableMinimized = AXUIElementCopyAttributeValue(candidate, kAXMinimizedAttribute as CFString, &minimizedValue) == .success
            let minimized = readableMinimized ? minimizedValue as? Bool : nil
            return TeamsCallWindowState(
                kind: minimized == nil ? .unreadable : (transition == nil
                    ? TeamsParticipantParser.callWindowKind(node) : TeamsParticipantParser.endTransitionKind(node)),
                focused: CFEqual(candidate, window),
                minimized: minimized ?? true,
                visible: windowBounds(candidate).flatMap { visibleWindowNumber(pid: pid, bounds: $0, windows: descriptions) } != nil,
                bound: bound.map { CFEqual($0.window, candidate) } ?? false
            )
        }
        var destroyed = false
        if let bound, !states.contains(where: \.bound) {
            var role: AnyObject?
            destroyed = AXUIElementCopyAttributeValue(bound.window, kAXRoleAttribute as CFString, &role) == .invalidUIElement
        }
        if let transition, endTransitionDecision(states, trustedBinding: bound?.trustedLifecycle == true,
                                                  sameIdentity: TeamsProcessIdentity.read(pid) == transition.processIdentity,
                                                  sameWindow: transition.windowNumber == windowNumber && bound.map({ CFEqual($0.window, window) }) == true,
                                                  boundWindowDestroyed: destroyed,
                                                  budget: transition.budget,
                                                  at: ProcessInfo.processInfo.systemUptime) == .invalidate {
            // Recheck after the scan: AX can overrun the deadline. A live return is never restored.
            return unavailable(states.contains(where: { $0.kind == .call }) ? "call_changed" : "ambiguous_call")
        }
        if let transition {
            // Revalidate after the potentially blocking AX scan as well as before each re-read.
            var currentFocus: AnyObject?
            var currentMinimized: AnyObject?
            guard AXIsProcessTrusted(), !app.isHidden,
                  AXUIElementCopyAttributeValue(root, kAXFocusedWindowAttribute as CFString, &currentFocus) == .success,
                  let currentFocus, CFGetTypeID(currentFocus) == AXUIElementGetTypeID(),
                  CFEqual(unsafeBitCast(currentFocus, to: AXUIElement.self), window),
                  AXUIElementCopyAttributeValue(window, kAXMinimizedAttribute as CFString, &currentMinimized) == .success,
                  currentMinimized as? Bool == false,
                  let currentBounds = windowBounds(window),
                  let currentWindows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]],
                  visibleWindowNumber(pid: pid, bounds: currentBounds, windows: currentWindows) == windowNumber
            else { return unavailable(AXIsProcessTrusted() ? "window_not_visible" : "permission_denied") }
            guard transition.budget.isOpen(at: ProcessInfo.processInfo.systemUptime) else { return unavailable("ambiguous_call") }
        }
        if var terminal = bound, cleanCallEnded(states, hadBinding: terminal.trustedLifecycle, boundWindowDestroyed: destroyed) {
            terminal.ended = true
            terminal.containers = []
            lock.withLock { containerCache = terminal }
            return MeetingSpeakerSnapshot(available: false, participants: [], speaking: [], processId: UInt32(pid),
                                          processStartedAtMs: processStartedAtMs, windowId: terminal.windowId, callEnded: true)
        }
        if let reason = callAssociationReason(states) {
            let sameWindow = bound.map { CFEqual($0.window, window) && $0.windowNumber == windowNumber } ?? false
            let kernelMatches = bound?.processIdentity != nil && bound?.processIdentity == currentIdentity
            let budget = transition?.budget ?? TeamsEndTransitionBudget(startedAt: ProcessInfo.processInfo.systemUptime)
            if let bound, let identity = bound.processIdentity,
               canAwaitSupportedEnd(states, trustedBinding: bound.trustedLifecycle && !bound.ended,
                                    sameIdentity: sameWindow && kernelMatches, budget: budget,
                                    at: ProcessInfo.processInfo.systemUptime) {
                if transition == nil {
                    log.notice("call end transition: bound=true, trusted=true, kernel_matches=true, same_window=true, max_ms=2000")
                }
                let reconciliation = transition ?? EndTransition(budget: budget, windowId: bound.windowId,
                                                                 processStartedAtMs: processStartedAtMs, processIdentity: identity,
                                                                 windowNumber: windowNumber)
                Thread.sleep(forTimeInterval: min(0.05, max(0, budget.deadline - ProcessInfo.processInfo.systemUptime)))
                return autoreleasepool { snapshotInsidePool(appId: appId, transition: reconciliation) }
            }
            log.notice("call association unavailable: trusted=\(bound?.trustedLifecycle == true), bound_window=\(states.contains(where: \.bound)), same_window=\(sameWindow), kernel_matches=\(kernelMatches), call_count=\(states.filter { $0.kind == .call }.count), unknown_count=\(states.filter { $0.kind == .unreadable }.count), transition=\(transition != nil)")
            // The main window or a side window in front of the still-open bound call pauses it.
            return unavailable(reason, boundWindowPresent: transition == nil && states.contains(where: \.bound))
        }

        guard let focusedIndex = states.firstIndex(where: \.focused) else { return unavailable("window_unavailable") }
        let focusedNode = nodes[focusedIndex]
        var scan: (snapshot: MeetingSpeakerSnapshot, containers: [AccessibilityParticipantNode])
        let active = TeamsParticipantParser.hasNativeCallControls(focusedNode)
        // `bound` already matched the pid, process start time and kernel identity.
        let resume = bound.map {
            resumeDecision(paused: $0.paused, sameProcess: !$0.ended, sameWindow: CFEqual($0.window, window),
                           sameWindowNumber: $0.windowNumber == windowNumber, callControls: active)
        } ?? .replace
        if resume == .wait { return unavailable("layout_unavailable", boundWindowPresent: true) }
        let previous = resume == .resume ? bound : nil
        let windowId = previous?.windowId ?? UUID().uuidString
        if lookupTransient {
            // The cached kernel birth/executable and actual AX/CG window must all match. Do not
            // collect names while app-registration metadata is unavailable, even from readable tiles.
            guard previous != nil, active else { return unavailable("app_unavailable") }
            scan = (MeetingSpeakerSnapshot(available: false, participants: [], speaking: [], unavailableReason: "app_lookup_transient"), [])
        } else if let previous, Date() < previous.refreshAfter, !previous.containers.isEmpty {
            scan = TeamsParticipantParser.scan(previous.containers.map(AccessibilityParticipantNode.init))
            if !scan.snapshot.available { scan = TeamsParticipantParser.scan([focusedNode]) }
        } else {
            scan = TeamsParticipantParser.scan([focusedNode])
        }
        guard scan.snapshot.available || active else {
            return unavailable("layout_unavailable", boundWindowPresent: previous != nil && transition == nil)
        }
        lock.withLock {
            containerCache = ContainerCache(
                pid: pid, application: app, processIdentity: currentIdentity ?? previous?.processIdentity, processStartedAtMs: processStartedAtMs, window: window,
                windowNumber: windowNumber, windowId: windowId,
                containers: scan.containers.map(\.element),
                refreshAfter: previous.flatMap { Date() < $0.refreshAfter ? $0.refreshAfter : nil }
                    ?? Date().addingTimeInterval(fullScanInterval),
                trustedLifecycle: previous?.trustedLifecycle == true || TeamsParticipantParser.hasNativeCallControls(focusedNode)
            )
        }
        scan.snapshot.processId = UInt32(pid)
        scan.snapshot.processStartedAtMs = processStartedAtMs
        scan.snapshot.windowId = windowId
        scan.snapshot.callActive = active
        if !scan.snapshot.available && scan.snapshot.unavailableReason == nil { scan.snapshot.unavailableReason = "roster_unavailable" }
        return scan.snapshot
    }

    static func canUseCachedProcess(registrations: Int, registeredPID: pid_t?, launchDateAvailable: Bool,
                                    cached: TeamsProcessIdentity?, current: TeamsProcessIdentity?, terminated: Bool) -> Bool {
        guard let cached, let current, cached == current, !terminated else { return false }
        return registrations == 0 || (registrations == 1 && registeredPID == cached.pid && !launchDateAvailable)
    }

    static func cleanCallEnded(_ windows: [TeamsCallWindowState], hadBinding: Bool, boundWindowDestroyed: Bool) -> Bool {
        guard hadBinding, !windows.isEmpty,
              !windows.contains(where: { $0.kind == .call || $0.kind == .unreadable }),
              let focused = windows.first(where: \.focused), focused.visible, !focused.minimized
        else { return false }
        if let bound = windows.first(where: \.bound) {
            return (bound.kind == .prejoin || bound.kind == .postcall) && bound.focused && bound.visible && !bound.minimized
        }
        return boundWindowDestroyed
    }

    static func canAwaitSupportedEnd(_ windows: [TeamsCallWindowState], trustedBinding: Bool, sameIdentity: Bool,
                                    budget: TeamsEndTransitionBudget, at uptime: TimeInterval) -> Bool {
        guard trustedBinding, sameIdentity, budget.isOpen(at: uptime),
              windows.filter(\.bound).count == 1, let bound = windows.first(where: \.bound),
              bound.kind == .unreadable, bound.focused, bound.visible, !bound.minimized
        else { return false }
        return windows.filter { !$0.bound }.allSatisfy { $0.kind != .call && $0.kind != .unreadable }
    }

    static func endTransitionDecision(_ windows: [TeamsCallWindowState], trustedBinding: Bool, sameIdentity: Bool,
                                      sameWindow: Bool = true, boundWindowDestroyed: Bool = false,
                                      budget: TeamsEndTransitionBudget, at uptime: TimeInterval) -> TeamsEndTransitionDecision {
        guard trustedBinding, sameIdentity, budget.isOpen(at: uptime) else { return .invalidate }
        guard sameWindow || boundWindowDestroyed else { return .invalidate }
        if cleanCallEnded(windows, hadBinding: true, boundWindowDestroyed: boundWindowDestroyed) { return .cleanEnd }
        guard sameWindow else { return .invalidate }
        return canAwaitSupportedEnd(windows, trustedBinding: true, sameIdentity: true, budget: budget, at: uptime) ? .wait : .invalidate
    }

    /// Optional static-control override for the audio detector. This never collects participants.
    static func callEligibility(appId: String) -> Bool? {
        guard appId == teamsBundleId, AXIsProcessTrusted() else { return nil }
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: appId)
        guard apps.count == 1, let app = apps.first else { return nil }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        exposeWebContent(root, processKey: "\(app.processIdentifier):eligibility")
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(root, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement], !windows.isEmpty else { return nil }
        return TeamsParticipantParser.callEligibility(windows.map(AccessibilityParticipantNode.init))
    }

    static func callAssociationReason(_ windows: [TeamsCallWindowState]) -> String? {
        let calls = windows.filter { $0.kind == .call }
        guard !windows.contains(where: { $0.kind == .unreadable }), calls.count == 1,
              let call = calls.first, call.focused
        else { return "ambiguous_call" }
        return call.minimized || !call.visible ? "window_not_visible" : nil
    }

    /// Only PID, visibility and geometry are inspected; titles and unrelated window content are ignored.
    static func visibleWindowNumber(pid: pid_t, bounds: CGRect, windows: [[String: Any]]) -> UInt32? {
        let matches: [UInt32] = windows.compactMap { window in
            guard (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
                  (window[kCGWindowIsOnscreen as String] as? Bool) == true,
                  (window[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  ((window[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 0) > 0,
                  let rect = window[kCGWindowBounds as String] as? [String: Any],
                  let x = rect["X"] as? Double, let y = rect["Y"] as? Double,
                  let width = rect["Width"] as? Double, let height = rect["Height"] as? Double,
                  abs(x - bounds.minX) < 2, abs(y - bounds.minY) < 2,
                  abs(width - bounds.width) < 2, abs(height - bounds.height) < 2,
                  let number = window[kCGWindowNumber as String] as? NSNumber
            else { return nil }
            return number.uint32Value
        }
        guard matches.count == 1, let match = matches.first,
              let index = windows.firstIndex(where: { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == match })
        else { return nil }
        // On-screen metadata includes fully covered windows. A foreground opaque window covering
        // this entire rectangle makes the participant state unavailable without taking screenshots.
        for window in windows[..<index] {
            guard (window[kCGWindowIsOnscreen as String] as? Bool) == true,
                  (window[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  ((window[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 0) >= 0.95,
                  let rect = window[kCGWindowBounds as String] as? [String: Any],
                  let x = rect["X"] as? Double, let y = rect["Y"] as? Double,
                  let width = rect["Width"] as? Double, let height = rect["Height"] as? Double
            else { continue }
            if CGRect(x: x, y: y, width: width, height: height).contains(bounds) { return nil }
        }
        return match
    }

    private static func windowBounds(_ window: AXUIElement) -> CGRect? {
        var position: AnyObject?
        var size: AnyObject?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &position) == .success,
              AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &size) == .success,
              let position, let size,
              CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID()
        else { return nil }
        var point = CGPoint.zero
        var dimensions = CGSize.zero
        guard AXValueGetValue(unsafeBitCast(position, to: AXValue.self), .cgPoint, &point),
              AXValueGetValue(unsafeBitCast(size, to: AXValue.self), .cgSize, &dimensions)
        else { return nil }
        return CGRect(origin: point, size: dimensions)
    }

    static func merge(_ a: MeetingSpeakerSnapshot, _ b: MeetingSpeakerSnapshot) -> MeetingSpeakerSnapshot {
        func union(_ x: [String], _ y: [String]) -> [String] { x + y.filter { !x.contains($0) } }
        return MeetingSpeakerSnapshot(
            available: a.available || b.available,
            participants: union(a.participants, b.participants),
            speaking: union(a.speaking, b.speaking),
            duplicateNames: a.duplicateNames || b.duplicateNames,
            duplicateDisplayNames: union(a.duplicateDisplayNames, b.duplicateDisplayNames)
        )
    }

    private static func exposeWebContent(_ root: AXUIElement, processKey: String) {
        let isNew = lock.withLock { exposedProcesses.insert(processKey).inserted }
        if isNew { AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue) }
    }
}
