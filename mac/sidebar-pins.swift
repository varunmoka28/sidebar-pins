// Sidebar Pins.app keeps the chats you work in at the top of the OpenBot sidebar, and asks before it takes one away.
// Runs on your Mac, started at login by ~/Library/LaunchAgents/net.sidebarpins.app.plist (see install.sh).
//
// server/sidebar-pins.py decides which chats. This app fetches that plan and presses "Pin" or
// "Unpin" in OpenBot's own right-click menu through macOS Accessibility, because OpenBot has no other way to pin.
// - It presses only those two entries and the folders that hide a row. It never types, moves the mouse or brings OpenBot to the front.
// - It presses only when it could read the whole sidebar and exactly one row there reads like the chat, and only in the menu that it
//   opened itself. While another menu is open in OpenBot, it presses nothing at all.
// - It pins on its own only while nobody has touched the Mac for some seconds and the microphone is off.
// - It unpins only after a click on Close. Keep puts the card away until the next work in that chat has ended. A Close that could
//   not be carried out yet lapses as soon as something new happens in that chat.
// - It does nothing, and shows no card, while its plan is older than 15 minutes.
// - It reads the sidebar, and of the open chat only the message box, to put the cursor back. Its log holds names, no messages.
// It needs the Accessibility switch once per build: a new build under an old entry shows the switch as on, and macOS still
// refuses it. install.sh therefore clears the entry. The waiting times come with the plan, so that they need no new build.
// Never start a build from another folder without --folder: that alone makes such an entry.
//
// Test without the server: "Sidebar Pins" --folder <folder with plan.json>.   One look at OpenBot: --look <file>.
// Test of the decisions, and of the pressing part on a made-up sidebar: test/fake.swift, built with -D SELFTEST.
import Cocoa
import ApplicationServices
import CoreAudio
import WebKit

// ---------------------------------------------------------------- the plan and what this Mac remembers

struct Item: Codable {
    let key, kind, name: String      // kind is "agent" or "channel"
    let folders: [String]?           // the headers of the folders that hold the row while it is not pinned, the outermost first
    let quiet: Double?               // since when nothing happens there
    let html: String?                // the drawn card
}
struct Plan: Codable {
    let written: Double
    let server: String
    let pinned: [String]             // what is pinned now
    let pin, close: [Item]
    let calm, settle, patience: Double?      // seconds, only to tune the waiting without a rebuild
}
struct Answer: Codable { var quiet: Double; var close: Bool; var at: Double; var done: Bool; var item: Item }
struct Memory: Codable {
    var answers: [String: Answer] = [:]      // the last click on a card, per chat
    var changed: [String: Double] = [:]      // when this app pinned or unpinned a chat
    var did: [String: Double] = [:]          // only the pins, for the server
    var asked = false                        // macOS was asked for the Accessibility switch
    var right: Double?, bottom: Double?      // where the cards were dragged to
}

let version = "3"
let arguments = CommandLine.arguments
func option(_ name: String) -> String? { arguments.firstIndex(of: name).flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil } }
let testing = option("--folder") != nil
let folder = option("--folder") ?? NSHomeDirectory() + "/.local/state/sidebar-pins"
// Optional settings for fetching the plan: ~/.config/sidebar-pins/mac.json or command-line flags.
// sshHost empty (default) means the OpenBot server is on this Mac and shares the folder directly.
let macConfigPath = NSHomeDirectory() + "/.config/sidebar-pins/mac.json"
let macConfig: [String: Any] = (try? Data(contentsOf: URL(fileURLWithPath: macConfigPath))).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
let sshHost = option("--ssh-host") ?? macConfig["sshHost"] as? String ?? ""
let remoteDir = option("--remote-dir") ?? macConfig["remoteDir"] as? String ?? "$HOME/.local/state/sidebar-pins"
let defaultServer = option("--server") ?? macConfig["serverName"] as? String ?? "Local"
let logFile = testing ? folder + "/log.txt" : NSHomeDirectory() + "/Library/Logs/sidebar-pins.log"
try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
func file(_ name: String) -> URL { URL(fileURLWithPath: folder + "/" + name) }
func now() -> Double { Date().timeIntervalSince1970 }

var lines = [String]()      // the last lines of the log also go to the server, so that the server script can check on the app
let clock: DateFormatter = { let f = DateFormatter(); f.dateFormat = "dd MMM HH:mm:ss"; f.locale = Locale(identifier: "en_GB"); return f }()
func log(_ text: String) {
    let line = clock.string(from: Date()) + "  " + text
    DispatchQueue.main.async {
        lines = Array((lines + [line]).suffix(25))
        if let size = (try? FileManager.default.attributesOfItem(atPath: logFile))?[.size] as? Int, size > 500_000 {
            try? FileManager.default.removeItem(atPath: logFile + ".old")
            try? FileManager.default.moveItem(atPath: logFile, toPath: logFile + ".old")
        }
        if !FileManager.default.fileExists(atPath: logFile) { FileManager.default.createFile(atPath: logFile, contents: nil, attributes: [.posixPermissions: 0o600]) }
        guard let h = FileHandle(forWritingAtPath: logFile) else { return }
        h.seekToEndOfFile(); h.write((line + "\n").data(using: .utf8)!); h.closeFile()
    }
}

// ---------------------------------------------------------------- is the user busy?

enum Touch { case any, key, click, right }      // any: also a mouse move; key: also Fn or Command alone, which may start a dictation; click: with any button
func untouched(_ by: Touch = .any) -> Double {      // seconds since the last one
    #if SELFTEST
    return fakeIdle(by)
    #else
    let kinds: [CGEventType]
    switch by {
    case .any: kinds = [CGEventType(rawValue: ~0)!]
    case .key: kinds = [.keyDown, .flagsChanged]
    case .click: kinds = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
    case .right: kinds = [.rightMouseDown]
    }
    return kinds.map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }.min()!
    #endif
}
func microphoneInUse() -> Bool {      // the user dictates: the words arrive as one paste when the microphone goes off
    #if SELFTEST
    return fakeMicrophone
    #else
    func number(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32 {
        var a = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var v: UInt32 = 0, size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(id, &a, 0, nil, &size, &v) == noErr ? v : 0
    }
    guard #available(macOS 14.2, *) else { return false }
    var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size) == noErr, size > 0 else { return false }
    var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &ids) == noErr else { return false }
    return ids.contains { $0 != 0 && number($0, kAudioProcessPropertyIsRunningInput) != 0 }
    #endif
}
var voice = (since: 0.0, seen: 0.0)      // since when the microphone is in use, and when that was looked at last
func speaking() -> Bool {      // on the main thread
    let t = now()
    guard microphoneInUse() else { voice.since = 0; return false }
    if voice.since == 0 || t - voice.seen > 10 { voice.since = t }      // nobody looked for a while: it may have been off meanwhile
    voice.seen = t
    return t - voice.since < 600      // a long call does not stop the pins for ever
}
func calm(_ seconds: Double) -> Bool {      // on the main thread
    if speaking() { return false }
    let session = CGSessionCopyCurrentDictionary() as? [String: Any]
    if session == nil || (session?["CGSSessionScreenIsLocked"] as? NSNumber)?.boolValue == true { return false }
    return NSEvent.pressedMouseButtons == 0 && NSEvent.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift, .function]) && untouched() >= seconds
}

// ---------------------------------------------------------------- OpenBot's sidebar

func value(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
    var v: CFTypeRef?
    return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
}
func press(_ e: AXUIElement, _ action: String = kAXPressAction) -> Bool { AXUIElementPerformAction(e, action as CFString) == .success }
func tidy(_ s: String) -> String { s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ") }
struct Part { let element: AXUIElement; let role, name: String }

// In a list of values a failed one comes as an AXValue that holds the error. "No value" and "not supported" are normal answers.
func unanswered(_ v: AnyObject) -> Bool {
    guard CFGetTypeID(v) == AXValueGetTypeID(), AXValueGetType(v as! AXValue) == .axError else { return false }
    var code: Int32 = 0
    return AXValueGetValue(v as! AXValue, .axError, &code) && [AXError.cannotComplete, .invalidUIElement, .failure].contains { $0.rawValue == code }
}
// Everything below `root` that fits, in the order of the page, and whether everything there answered. `last` starts at the end, where
// OpenBot puts an open menu. `first` stops at the first one that fits.
func scan(_ root: AXUIElement, last: Bool = false, first: Bool = false, budget: Int = 8000, _ fits: (Part) -> Bool) -> (found: [Part], whole: Bool) {
    let names = [kAXRoleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXChildrenAttribute] as CFArray
    let ends: Set<String> = ["AXCheckBox", "AXToggleButton", "AXStaticText", "AXImage", "AXTextField", "AXTextArea", "AXMenuItem"]
    var found = [Part](), whole = true, left = budget
    let end = now() + 8      // OpenBot may hang
    func visit(_ e: AXUIElement, _ depth: Int) {
        if first && !found.isEmpty { return }
        if left <= 0 || now() > end { whole = false; return }
        left -= 1
        var out: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(e, names, AXCopyMultipleAttributeOptions(), &out) == .success,
              let v = out as? [AnyObject], v.count == 4 else { whole = false; return }
        if v.contains(where: unanswered) { whole = false }
        let title = v[1] as? String ?? ""
        let part = Part(element: e, role: v[0] as? String ?? "", name: tidy(title.isEmpty ? v[2] as? String ?? "" : title))
        if fits(part) { found.append(part); return }
        if ends.contains(part.role) || (part.name == "Conversation" && depth < 40) { return }
        let below = v[3] as? [AXUIElement] ?? []
        if depth == 0 { if !below.isEmpty { whole = false }; return }
        for child in last ? below.reversed() : below { visit(child, depth - 1) }
    }
    visit(root, 40)
    return (found, whole)
}
func parts(_ root: AXUIElement, last: Bool = false, first: Bool = false, budget: Int = 8000, _ fits: (Part) -> Bool) -> [Part] {
    scan(root, last: last, first: first, budget: budget, fits).found
}

struct Sidebar { let process: pid_t; let window, list: AXUIElement }
enum Sight { case open(Sidebar), closed(String) }
let openBot = "app.openbot.desktop"
func sidebar(_ server: String) -> Sight {
    #if SELFTEST
    let process = getpid()
    #else
    guard let process = NSRunningApplication.runningApplications(withBundleIdentifier: openBot).first?.processIdentifier else { return .closed("OpenBot is not open") }
    #endif
    let app = AXUIElementCreateApplication(process)
    AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 1.5)      // for every question to every program
    AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)      // Electron shows its controls only on request
    var why = "OpenBot shows no window"
    for window in value(app, kAXWindowsAttribute) as? [AXUIElement] ?? [] {
        if (value(window, kAXMinimizedAttribute) as? NSNumber)?.boolValue == true { continue }
        let groups = parts(window) { ["Pages", "Agent navigation"].contains($0.name) && $0.role == "AXGroup" }
        guard let pages = groups.first(where: { $0.name == "Pages" }) else { continue }
        let menu = "Open server menu for " + server
        guard !parts(pages.element, first: true, { ["AXPopUpButton", "AXButton"].contains($0.role) && ($0.name == menu || $0.name.hasPrefix(menu + ",")) }).isEmpty else { why = "OpenBot shows another server"; continue }
        guard let list = groups.first(where: { $0.name == "Agent navigation" }) else { why = "OpenBot shows a page without the sidebar"; continue }
        return .open(Sidebar(process: process, window: window, list: list.element))
    }
    return .closed(why)
}

// OpenBot stops drawing while its window is covered completely, so a menu would open only when the user looks at it again.
func inSight(_ process: pid_t, _ frame: CGRect?) -> Bool {
    #if SELFTEST
    return fakeInSight
    #else
    var ids = [CGDirectDisplayID](repeating: 0, count: 16), n: UInt32 = 0
    CGGetActiveDisplayList(16, &ids, &n)
    let screens = ids.prefix(Int(n)).map(CGDisplayBounds)
    var above = [CGRect](), any = false
    for w in CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? [] {      // the front window first
        guard (w[kCGWindowLayer as String] as? NSNumber)?.intValue == 0, let b = w[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: b) else { continue }
        if (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == process && r.width > 400 && r.height > 300 {
            let points = stride(from: 0.03, to: 1, by: 0.047).flatMap { x in stride(from: 0.03, to: 1, by: 0.047).map { y in CGPoint(x: r.minX + r.width * x, y: r.minY + r.height * y) } }
            let free = points.contains { p in screens.contains { $0.contains(p) } && !above.contains { $0.contains(p) } }
            if let f = frame, abs(f.minX - r.minX) < 3, abs(f.minY - r.minY) < 3, abs(f.width - r.width) < 3, abs(f.height - r.height) < 3 { return free }
            any = any || free
        }
        if (w[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1 > 0.9 { above.append(r) }
    }
    return any
    #endif
}
func frame(_ e: AXUIElement) -> CGRect? {
    guard let p = value(e, kAXPositionAttribute), let z = value(e, kAXSizeAttribute), CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(z) == AXValueGetTypeID() else { return nil }
    var at = CGPoint.zero, size = CGSize.zero
    return AXValueGetValue(p as! AXValue, .cgPoint, &at) && AXValueGetValue(z as! AXValue, .cgSize, &size) ? CGRect(origin: at, size: size) : nil
}

// The rows that read as this chat: "Design, pinned channel. 2 new replies" or "Chiori, Character design. Last message".
// nil: for four seconds no look at the sidebar was complete, so there may be a second row like it.
func rows(_ s: Sidebar, _ item: Item, pinned: Bool) -> [AXUIElement]? {
    let name = tidy(item.name), mark = name + ", pinned "
    return until(4) { () -> [AXUIElement]? in
        let look = scan(s.list) { p in
            guard p.role == "AXCheckBox" || p.role == "AXToggleButton" else { return false }
            if p.name.hasPrefix(mark) {
                let rest = p.name.dropFirst(mark.count)
                return pinned && (rest == item.kind || rest.hasPrefix(item.kind + ".") || rest.hasPrefix(item.kind + ","))
            }
            return !pinned && (p.name == name || p.name.hasPrefix(name + ", ") || p.name.hasPrefix(name + ". "))
        }
        return look.whole ? look.found.map { $0.element } : nil
    }
}
// The header of a folder: "Channels" while it is open, "Channels 7 chats 1 unread" while it is closed. "Channels 2" is another folder,
// and "Channels 14:05" is a thread with that name.
func header(_ s: Sidebar, _ folder: String, open: Bool) -> AXUIElement? {
    let name = tidy(folder)
    return parts(s.list, first: true) { p in
        guard p.role == "AXButton", p.name.hasPrefix(name) else { return false }
        let rest = String(p.name.dropFirst(name.count))
        guard rest.isEmpty || rest.range(of: "^( [0-9]+ chats?)?( [0-9]+ unread)?$", options: .regularExpression) != nil else { return false }
        return ((value(p.element, "AXExpanded") as? NSNumber)?.boolValue ?? rest.isEmpty) == open
    }.first?.element
}
func anyHeader(_ s: Sidebar) -> AXUIElement? { parts(s.list, first: true) { $0.role == "AXButton" && value($0.element, "AXExpanded") != nil }.first?.element }
func openMenu(_ s: Sidebar) -> Part? {      // looks again for up to a second when a look was not complete
    var menu: Part?
    _ = until(1) { () -> Bool? in
        let look = scan(s.window, last: true, first: true) { $0.role == "AXMenu" }
        menu = look.found.first
        return menu != nil || look.whole ? true : nil
    }
    return menu
}
// OpenBot numbers a row and its menu alike: "contextmenu-cl-5-trigger" and "contextmenu-cl-5-content-cl-9".
func number(_ e: AXUIElement) -> String {
    #if SELFTEST
    return value(e, "AXIdentifier") as? String ?? ""
    #else
    return value(e, "AXDOMIdentifier") as? String ?? ""
    #endif
}
func isMenu(_ menu: String, of row: String) -> Bool? {      // nil: OpenBot does not say
    guard row.hasSuffix("-trigger"), menu.contains("-content") else { return nil }
    return menu.hasPrefix(String(row.dropLast(7)) + "content")
}
func otherTab(_ s: Sidebar) -> Bool {      // a tab like Unread hides rows
    guard let tabs = parts(s.list, first: true, { $0.role == "AXTabGroup" }).first else { return false }
    return parts(tabs.element) { $0.role == "AXRadioButton" }.contains { (value($0.element, kAXValueAttribute) as? NSNumber)?.boolValue == true && !$0.name.hasPrefix("All") }
}
// Where the user types. A press on a folder takes the cursor along, so it has to be put back.
let typing: Set<String> = ["AXTextArea", "AXTextField", "AXComboBox"]
func writing(_ s: Sidebar) -> AXUIElement? {      // the text field that has the cursor now
    guard let e = value(AXUIElementCreateApplication(s.process), kAXFocusedUIElementAttribute), CFGetTypeID(e) == AXUIElementGetTypeID() else { return nil }
    return typing.contains(value(e as! AXUIElement, kAXRoleAttribute) as? String ?? "") ? (e as! AXUIElement) : nil
}
func messageBox(_ s: Sidebar) -> AXUIElement? {
    guard let chat = parts(s.window, first: true, { $0.role == "AXGroup" && $0.name == "Conversation" }).first else { return nil }
    return parts(chat.element, last: true, first: true, budget: 500) { typing.contains($0.role) }.first?.element
}
func until<T>(_ seconds: Double, _ look: () -> T?) -> T? {
    let end = now() + seconds
    repeat { if let x = look() { return x }; Thread.sleep(forTimeInterval: 0.06) } while now() < end
    return nil
}

enum Outcome { case done(String), wait(String), failed(String) }

// Pins or unpins one chat. `again`: an earlier try failed. `wanted`: does it still have to happen? `speaking`: does the user dictate?
func change(_ job: Job, again: Bool, _ plan: Plan, wanted: () -> Bool, speaking: () -> Bool) -> Outcome {
    let result = attempt(job, again: again, plan, wanted, speaking)
    if case .failed = result, case .closed(let why) = sidebar(plan.server) { return .wait(why) }      // the user went to another page meanwhile
    return result
}
func attempt(_ job: Job, again: Bool, _ plan: Plan, _ wanted: () -> Bool, _ speaking: () -> Bool) -> Outcome {
    let item = job.item, pin = job.pin, unread = "the sidebar could not be read completely"
    let s: Sidebar
    switch sidebar(plan.server) {
    case .closed(let why): return .wait(why)
    case .open(let found): s = found
    }
    if openMenu(s) != nil { return .wait("a menu is open in OpenBot") }
    guard let top = rows(s, item, pinned: true) else { return .failed(unread) }
    if pin && !top.isEmpty { return .done("was so already") }
    if otherTab(s) { return .wait("the sidebar shows another tab") }
    guard inSight(s.process, frame(s.window)) else { return .wait("OpenBot is covered by other windows") }

    let began = now(), settle = min(3, max(0.2, plan.settle ?? 0.6)), patience = min(8, max(1, plan.patience ?? 3))
    let word = pin ? "Pin" : "Unpin", title = item.kind == "agent" ? "Agent actions" : "Channel actions"
    let cursor = writing(s) ?? messageBox(s).flatMap { (value($0, kAXFocusedAttribute) as? NSNumber)?.boolValue == true ? $0 : nil }
    var opened = [String]()                               // the folders that were opened for this
    var asked = 0.0, id = "", mine: AXUIElement?, gone = false      // when the menu was asked for, the number of its row, our menu, and whether it is closed again

    // Asked right before every press that starts something. The quickest question comes last.
    func stop() -> Outcome? {
        if !wanted() { return .wait("it is not wanted any more") }
        if openMenu(s) != nil { return .wait("a menu is open in OpenBot") }
        if speaking() { return .wait("the microphone is on") }
        let touched = job.alone ? untouched() : min(untouched(.key), untouched(.right))
        return touched < now() - job.from ? .wait("the user came back") : nil
    }
    // Ours is the first menu that came after we asked and has the number of our row; every other one is the user's. A right-click opens a
    // menu too, also on the same row. Where OpenBot gives no numbers the name has to fit, and any click or key makes it the user's.
    let ours = { (menu: Part) -> Bool in
        let n = number(menu.element), since = now() - asked
        if let m = mine { return CFEqual(m, menu.element) || (!n.isEmpty && number(m) == n) }
        guard asked > 0, untouched(.right) > since else { return false }
        guard isMenu(n, of: id) ?? (menu.name == title && min(untouched(.click), untouched(.key)) > since) else { return false }
        mine = menu.element
        return true
    }
    // Did the user type, click or speak since we began? A mouse move alone needs no cursor.
    func back() -> Bool { speaking() || min(untouched(.key), untouched(.click)) < now() - began }
    // A press on a folder takes the cursor along, a moment later. Put it back where it was, unless the user clicked meanwhile or has a
    // menu open: that one would close.
    func cursorBack(within seconds: Double = 0) {
        guard let c = cursor, until(seconds, { writing(s) == nil ? true : nil }) != nil, openMenu(s).map(ours) ?? true,
              untouched(.click) > now() - began else { return }
        AXUIElementSetAttributeValue(c, kAXFocusedAttribute as CFString, kCFBooleanTrue)
    }
    defer {      // leave OpenBot as it was: no menu of ours, the same folders open, the cursor where it was
        let end = now() + 20
        // A press beside the user's own menu would close it. So wait until it is gone, and after 20 seconds leave everything as it is.
        let free = { () -> Bool in
            repeat {
                guard let menu = openMenu(s), !ours(menu) else { return true }
                Thread.sleep(forTimeInterval: 0.06)
            } while now() < end
            return false
        }
        let late = asked > 0 && !gone ? until(1.5, { openMenu(s) }) : nil      // ours may come only now
        if opened.isEmpty, let menu = late, ours(menu) {      // a press beside an open menu closes it; the second one puts the folder back
            let beside = { () -> AXUIElement? in item.folders?.first.flatMap { header(s, $0, open: true) ?? header(s, $0, open: false) } ?? anyHeader(s) }
            for _ in 0..<2 where free() { if let h = beside() { _ = press(h) }; Thread.sleep(forTimeInterval: 0.3) }
        }
        // When the user is back, a folder stays open: closing it would take the cursor away. Only a menu of ours has to go in any case.
        for f in opened.reversed() where free() {
            if let h = header(s, f, open: true), openMenu(s).map(ours) ?? !back() { _ = press(h); cursorBack(within: 0.5); Thread.sleep(forTimeInterval: 0.2) }
        }
        if asked > 0 || !opened.isEmpty, free() { cursorBack() }      // first the menu: the user may close it with a click
    }

    var place: [AXUIElement]?      // nil: no complete look
    let one = { () -> Bool? in place = rows(s, item, pinned: !pin); return place?.count == 1 ? true : nil }
    if until(pin ? 0 : 1, one) == nil && place?.isEmpty == true {
        guard pin else { return .done("is not at the top any more") }
        for f in item.folders ?? [] {
            let isOpen = until(opened.isEmpty ? 0 : 3) { () -> Bool? in header(s, f, open: true) != nil ? true : header(s, f, open: false) != nil ? false : nil }
            if isOpen == true { continue }
            guard isOpen == false, let h = header(s, f, open: false) else { return .failed("its folder \"\(f)\" is not in the sidebar") }
            if let why = stop() { return why }
            opened.append(f)      // before the press: one that OpenBot answers too late may still open it
            guard press(h) else { return .failed("its folder \"\(f)\" could not be opened") }
            cursorBack(within: 0.5)      // the user may begin to type while we wait for the rows
        }
        _ = until(3, one)
        if !opened.isEmpty { Thread.sleep(forTimeInterval: settle) }      // a folder that just opened draws its rows again
        _ = until(2, one)
    }
    guard let found = place else { return .failed(unread) }
    guard let there = found.first else { return .failed("its row is not in the sidebar") }
    guard found.count == 1 else { return .failed("more than one row reads like it") }
    if again { _ = press(there, "AXScrollToVisible"); Thread.sleep(forTimeInterval: 0.3) }
    id = number(there)
    if let why = stop() { return why }

    // From here on finish quickly and never stop halfway: an open menu listens to the keyboard.
    asked = now()
    guard press(there, kAXShowMenuAction) else { return .failed("its menu could not be asked for") }
    let entry = until(patience) { () -> AXUIElement? in
        guard let menu = openMenu(s), ours(menu), menu.name == title else { return nil }
        return parts(menu.element, first: true) { $0.role == "AXMenuItem" && $0.name == word }.first?.element
    }
    guard let button = entry else {
        let menu = openMenu(s)
        if let m = menu, !ours(m) { return .wait("the user has a menu open") }
        if menu == nil && min(untouched(.click), untouched(.key)) < now() - asked { return .wait("the user came back") }
        return .failed(menu == nil ? "its menu did not open" : "its menu has no " + word)
    }
    guard wanted() else { return .wait("it is not wanted any more") }
    guard press(button) else { return .failed(word + " could not be pressed") }
    let changed = until(3) { () -> Bool? in
        guard let top = rows(s, item, pinned: true), top.isEmpty != pin else { return nil }
        if pin { return true }
        Thread.sleep(forTimeInterval: 0.3)
        return rows(s, item, pinned: true)?.isEmpty == true ? true : nil
    }
    guard changed != nil else { return .failed("the sidebar did not change") }
    gone = until(1, { openMenu(s) == nil ? true : nil }) != nil
    return .done("in \(String(format: "%.1f", now() - began)) s")
}

// ---------------------------------------------------------------- what to do next (no buttons, no clock of its own: test/fake.swift checks it)

struct Try { var count = 0, next = 0.0; let name: String; let folders: [String]? }      // failed tries in a row, and when the next one may start
// at: which click on Close, 0 for a pin. from: what the user does after this stops it. alone: also a mouse move or a click does, else only
// a key and a right-click, because right after Close the hand is still on the mouse.
struct Job { let item: Item; let pin: Bool; let at, from: Double; let alone: Bool }
let pauses: [Double] = [60, 300, 900, 3600, 6 * 3600, 86400]      // for each chat alone, so that one that fails does not hold up the others
func pauseAfter(_ n: Int, pin: Bool) -> Double { pin ? pauses[min(n, pauses.count) - 1] : n % 3 == 2 ? 30 : 5 }

func fresh(_ plan: Plan?) -> Bool { now() - (plan?.written ?? 0) < 900 }
// A click on Close counts for the quiet time it was about. The newest plan says whether that still lasts, and the chat's name now.
func stillQuiet(_ a: Answer, _ plan: Plan) -> Item? { plan.close.first { $0.key == a.item.key && ($0.quiet ?? 0) == a.quiet } }
func wanted(_ job: Job, _ plan: Plan?, _ memory: Memory) -> Bool {
    guard let plan = plan, fresh(plan) else { return false }
    if job.pin { return plan.pin.contains { $0.key == job.item.key && $0.name == job.item.name } }
    guard let a = memory.answers[job.item.key], a.close, !a.done, a.at == job.at else { return false }
    return stillQuiet(a, plan)?.name == job.item.name
}
// Right after a click on Close the hand is still on the mouse, so only typing and dictation hold it up.
func atOnce(_ clicked: Double, microphone: Bool) -> Bool { now() - clicked < 6 && !microphone && untouched(.key) > now() - clicked }
func nextJob(_ plan: Plan, _ memory: Memory, _ tries: [String: Try], pause: Double, microphone: () -> Bool, calm: (Double) -> Bool) -> Job? {
    guard fresh(plan) else { return nil }
    let from = now()      // before the question whether the user is busy, so that nothing falls in between
    let free = { (key: String) in now() >= (tries[key]?.next ?? 0) }
    for a in memory.answers.values.filter({ $0.close && !$0.done && free($0.item.key) }).sorted(by: { $0.at < $1.at }) {
        guard let item = stillQuiet(a, plan) else { continue }
        let quick = atOnce(a.at, microphone: microphone())
        if quick || calm(3) { return Job(item: item, pin: false, at: a.at, from: quick ? a.at : from, alone: !quick) }
        return nil
    }
    guard let item = plan.pin.first(where: { plan.written > (memory.changed[$0.key] ?? 0) && memory.answers[$0.key]?.done != false && free($0.key) }), calm(pause) else { return nil }
    return Job(item: item, pin: true, at: 0, from: from, alone: true)
}
// What a new plan ends: a Close, when something new happened there, and the failed tries of a chat that left the plan, moved or got a new name.
func lapsed(_ memory: Memory, _ plan: Plan) -> [Answer] { memory.answers.values.filter { $0.close && !$0.done && stillQuiet($0, plan) == nil } }
func kept(_ tries: [String: Try], _ plan: Plan) -> [String: Try] {
    tries.filter { t in (plan.pin + plan.close).contains { $0.key == t.key && $0.name == t.value.name && $0.folders == t.value.folders } }
}
// The cards that are due.
func asks(_ plan: Plan?, _ memory: Memory) -> [Item] {
    guard let plan = plan, fresh(plan) else { return [] }
    return Array(plan.close.filter { i in
        let changed = memory.changed[i.key] ?? 0
        guard let a = memory.answers[i.key], a.quiet == i.quiet ?? 0 else { return plan.written > changed }
        return a.close && a.done && plan.written > changed + 20      // answered for this quiet time; asked again only when the server still sees it at the top
    }.prefix(3))
}

#if SELFTEST
selfTest()      // test/fake.swift; does not come back
#endif

// ---------------------------------------------------------------- one look, for checks: names and numbers only, presses nothing

if let out = option("--look") {
    var text = "version: \(version)\ntrusted: \(AXIsProcessTrusted())\nuntouched: \(Int(untouched())) s, key \(Int(untouched(.key))) s, click \(Int(untouched(.click))) s\nmicrophone in use: \(microphoneInUse())\ncalm: \(calm(10))\n"
    text += "in front: \(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "?")\n"
    if let p = NSRunningApplication.runningApplications(withBundleIdentifier: openBot).first { text += "OpenBot in sight: \(inSight(p.processIdentifier, nil))\n" }
    if AXIsProcessTrusted() {
        let start = now()
        switch sidebar(defaultServer) {
        case .closed(let why): text += "sidebar: \(why)\n"
        case .open(let s):
            let look = scan(s.list) { $0.role == "AXCheckBox" || $0.role == "AXToggleButton" }, rows = look.found
            text += "sidebar: open, \(rows.count) rows, everything answered: \(look.whole), found in \(Int((now() - start) * 1000)) ms, menu open: \(openMenu(s) != nil), window answered: \(scan(s.window) { $0.role == "AXMenu" }.whole), other tab: \(otherTab(s)), in sight: \(inSight(s.process, frame(s.window)))\n"
            let box = messageBox(s)
            text += "message box: \(box != nil), the cursor is in a text field: \(writing(s) != nil)\n"
            text += "rows with a number: \(rows.filter { number($0.element).hasSuffix("-trigger") }.count), such as \(rows.first.map { number($0.element) } ?? "none")\n"
            let pinned = rows.compactMap { p -> String? in p.name.range(of: ", pinned ").map { String(p.name[..<$0.lowerBound]) } }
            text += "pinned: " + pinned.joined(separator: " | ") + "\n"
            for f in (option("--folders") ?? "").split(separator: "|").map(String.init) { text += "folder \(f): closed \(header(s, f, open: false) != nil), open \(header(s, f, open: true) != nil)\n" }
        }
    }
    try? text.write(toFile: out, atomically: true, encoding: .utf8)
    exit(0)
}

// ---------------------------------------------------------------- the cards: Close or Keep

let ink = NSColor(red: 0.157, green: 0.133, blue: 0.169, alpha: 1), cream = NSColor(red: 1, green: 0.98, blue: 0.94, alpha: 1)
let orange = NSColor(red: 1, green: 0.66, blue: 0.42, alpha: 1)

final class Pill: NSButton {
    var fill = cream, click: () -> Void = {}
    convenience init(_ title: String, _ help: String, _ fill: NSColor, _ click: @escaping () -> Void) {
        self.init(frame: .zero)
        self.title = title; self.fill = fill; self.click = click
        isBordered = false; target = self; action = #selector(go); setAccessibilityLabel(help); toolTip = help
    }
    @objc func go() { click() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    override func draw(_ dirty: NSRect) {
        let pressed = isHighlighted, r = NSRect(x: 2, y: pressed ? 4 : 2, width: bounds.width - 4, height: bounds.height - 7), round = r.height / 2
        ink.setFill()
        if !pressed { NSBezierPath(roundedRect: r.offsetBy(dx: 0, dy: 3), xRadius: round, yRadius: round).fill() }
        let shape = NSBezierPath(roundedRect: r, xRadius: round, yRadius: round)
        fill.setFill(); shape.fill(); ink.setStroke(); shape.lineWidth = 2.5; shape.stroke()
        let t = NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 14, weight: .bold), .foregroundColor: ink]), s = t.size()
        t.draw(at: NSPoint(x: r.midX - s.width / 2, y: r.midY - s.height / 2))
    }
}
final class CardView: NSView {
    let item: Item, web: WKWebView
    var buttons = [Pill]()
    static let size = NSSize(width: 310, height: 152)
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { true }
    init(_ item: Item, again: Bool, answer: @escaping (Item, Bool) -> Void) {
        self.item = item
        let c = WKWebViewConfiguration()
        c.defaultWebpagePreferences.allowsContentJavaScript = false
        web = WKWebView(frame: NSRect(x: 0, y: 0, width: Self.size.width, height: 104), configuration: c)
        super.init(frame: NSRect(origin: .zero, size: Self.size))
        web.setValue(false, forKey: "drawsBackground")
        web.loadHTMLString(item.html ?? "", baseURL: nil)
        addSubview(web)
        buttons = [Pill(again ? "Try again" : "Close", "Close \(item.name): take it off the top of the sidebar", orange) { answer(item, true) },
                   Pill("Keep", "Keep \(item.name) at the top of the sidebar", cream) { answer(item, false) }]
        for (n, b) in buttons.enumerated() { b.frame = NSRect(x: 16 + CGFloat(n) * 141, y: 106, width: 133, height: 38); addSubview(b) }
    }
    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { let v = super.hitTest(point); return v is Pill || v == nil ? v : self }      // the drawing only moves the cards
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let lock = open(folder + "/lock", O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
if lock < 0 || flock(lock, LOCK_EX | LOCK_NB) != 0 { exit(0) }      // one at a time
let awake = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "watches for chats to pin")      // else macOS slows its clock down

let panel = NSPanel(contentRect: NSRect(origin: .zero, size: CardView.size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = false
panel.level = .floating; panel.hidesOnDeactivate = false; panel.becomesKeyOnlyIfNeeded = true
panel.isMovableByWindowBackground = true
panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
panel.setAccessibilityLabel("Sidebar Pins")
let deck = NSView(frame: NSRect(origin: .zero, size: CardView.size))
panel.contentView = deck

func load<T: Decodable>(_ type: T.Type, _ name: String) -> T? { (try? Data(contentsOf: file(name))).flatMap { try? JSONDecoder().decode(type, from: $0) } }
var memory = load(Memory.self, "memory.json") ?? Memory()
var plan = load(Plan.self, "plan.json")
func remember() {
    do { try JSONEncoder().encode(memory).write(to: file("memory.json"), options: .atomic) } catch { log("could not save what was clicked: \(error.localizedDescription)") }
}

var cards = [CardView](), placing = false
func place() {
    placing = true; defer { placing = false }
    if cards.isEmpty { panel.orderOut(nil); return }
    let spot = memory.right.flatMap { r in memory.bottom.map { NSPoint(x: r - 20, y: $0 + 20) } }
    let area = (NSScreen.screens.first { s in spot.map { s.frame.contains($0) } ?? false } ?? NSScreen.screens.first)?.visibleFrame ?? .zero
    let size = NSSize(width: CardView.size.width, height: CardView.size.height * CGFloat(cards.count))
    let right = min(memory.right ?? .infinity, area.maxX - 12), bottom = max(memory.bottom ?? -.infinity, area.minY + 12)
    panel.setFrame(NSRect(x: max(area.minX, right - size.width), y: min(bottom, max(area.minY, area.maxY - size.height)), width: size.width, height: size.height), display: true)
    deck.frame = NSRect(origin: .zero, size: size)
    for (n, c) in cards.enumerated() { c.frame.origin = NSPoint(x: 0, y: CGFloat(n) * CardView.size.height) }      // the oldest at the bottom
    panel.orderFrontRegardless()
}
func show() {
    let old = cards
    cards = asks(plan, memory).map { i in
        if let c = old.first(where: { $0.item.key == i.key }) {
            if c.item.html == i.html && c.item.quiet == i.quiet { return c }
        } else { log("asks: close \(i.name)?") }
        return CardView(i, again: (tries[i.key]?.count ?? 0) > 2, answer: answered)
    }
    for c in old where !cards.contains(c) { c.removeFromSuperview() }
    for c in cards where c.superview == nil { deck.addSubview(c) }
    place()
}
func askForSwitch() {
    _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    log("asked for the Accessibility switch")
}
func answered(_ item: Item, _ close: Bool) {
    let short = Item(key: item.key, kind: item.kind, name: item.name, folders: item.folders, quiet: item.quiet, html: nil)
    memory.answers[item.key] = Answer(quiet: item.quiet ?? 0, close: close, at: now(), done: !close, item: short)
    remember()
    if close { tries[item.key]?.next = 0 } else { tries[item.key] = nil }
    rest = 0
    log("\(close ? "Close" : "Keep") was clicked: \(item.name)")
    if close && !testing && !AXIsProcessTrusted() { askForSwitch() }      // only after a click, so never in a loop
    show()
    tick()
}

// ---------------------------------------------------------------- the work, one chat at a time

let hands = DispatchQueue(label: "pins"), line = DispatchQueue(label: "server")
var working = false, rest = 0.0, lastWait = "", trusted = false, wasFresh = true
var tries: [String: Try] = [:]
var misses: Int { tries.values.map { $0.count }.max() ?? 0 }      // of the chat that failed most often in a row, for the server

func took(_ new: Plan) {      // a new plan
    plan = new
    for a in lapsed(memory, new) {
        memory.answers[a.item.key] = nil; remember()
        log("Close has lapsed, something new happened there: \(a.item.name)")
    }
    tries = kept(tries, new)
    show()
}

func tick() {
    if AXIsProcessTrusted() != trusted { trusted.toggle(); log(trusted ? "Accessibility is on" : "Accessibility is off") }
    if !trusted {
        if !memory.asked && !testing {      // ask once, never in a loop
            memory.asked = true; remember()
            askForSwitch()
        }
        return
    }
    guard !working, now() >= rest, let given = plan else { return }
    let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier == openBot
    guard let job = nextJob(given, memory, tries, pause: front ? min(120, max(4, given.calm ?? 10)) : 3, microphone: microphoneInUse, calm: calm) else { return }
    working = true
    let again = tries[job.item.key] != nil
    hands.async {
        let result = change(job, again: again, given, wanted: { DispatchQueue.main.sync { wanted(job, plan, memory) } },      // the newest plan, not the one it began with
                            speaking: { DispatchQueue.main.sync { speaking() } })
        DispatchQueue.main.async { finished(job, result) }
    }
}
func finished(_ job: Job, _ result: Outcome) {
    working = false
    let item = job.item, pin = job.pin, what = (pin ? "pin " : "unpin ") + item.name
    switch result {
    case .done(let how):
        log("\(what): done, \(how)")
        lastWait = ""; tries[item.key] = nil; rest = now() + 2
        memory.changed[item.key] = now()
        if pin { memory.did[item.key] = now() } else { memory.did[item.key] = nil; if memory.answers[item.key]?.at == job.at { memory.answers[item.key]?.done = true } }
        memory.changed = memory.changed.filter { now() - $0.value < 40 * 86400 }
        memory.did = memory.did.filter { now() - $0.value < 86400 }
        remember(); fetch(soon: true)
    case .wait(let why):
        if lastWait != what + why { lastWait = what + why; log("\(what): waits, \(why)") }
        rest = now() + 5
    case .failed(let why):
        let n = (tries[item.key]?.count ?? 0) + 1
        log("\(what): failed, \(why) (try \(n))")
        tries[item.key] = Try(count: n, next: now() + pauseAfter(n, pin: pin), name: item.name, folders: item.folders)
        rest = now() + 5
        if !pin && n % 3 == 0 && memory.answers[item.key]?.at == job.at {      // so the card comes back instead of a silent failure
            memory.answers[item.key] = nil; remember(); show()
        }
    }
}

struct Report: Encodable { let time: Double; let version: String; let trusted: Bool; let misses: Int; let did: [String: Double]; let answers: [String: Answer]; let log: [String] }
var fetching = false, fetched = 0.0, fetchFailed = 0
func fetch(soon: Bool = false) {
    if testing { if let p = load(Plan.self, "plan.json"), p.written != plan?.written { took(p) }; return }
    let pause = soon ? 0 : untouched() < 600 ? 60 : 300.0
    if fetching { if soon { fetched = 0 }; return }      // what is under way does not know this pin or unpin yet: the next one follows at once
    if now() - fetched < pause { return }
    fetching = true; fetched = now()
    let report = (try? JSONEncoder().encode(Report(time: now(), version: version, trusted: AXIsProcessTrusted(), misses: misses, did: memory.did, answers: memory.answers, log: lines))) ?? Data("{}".utf8)
    line.async {
        var data = Data()
        if sshHost.isEmpty {
            try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            try? report.write(to: URL(fileURLWithPath: folder + "/mac.json"), options: .atomic)
            data = (try? Data(contentsOf: URL(fileURLWithPath: folder + "/plan.json"))) ?? Data()
        } else {
            let p = Process(), input = Pipe(), output = Pipe()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
            let remote = "d=\"\(remoteDir)\"; umask 077; mkdir -p \"$d\" && cat > \"$d/mac.new\" && mv \"$d/mac.new\" \"$d/mac.json\" && cat \"$d/plan.json\""
            p.arguments = ["-T", "-o", "BatchMode=yes", "-o", "ConnectTimeout=8", sshHost, remote]
            p.standardInput = input; p.standardOutput = output; p.standardError = FileHandle.nullDevice
            if (try? p.run()) != nil {
                DispatchQueue.global().asyncAfter(deadline: .now() + 25) { if p.isRunning { p.terminate() } }
                try? input.fileHandleForWriting.write(contentsOf: report)
                try? input.fileHandleForWriting.close()
                data = output.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
            }
        }
        let new = try? JSONDecoder().decode(Plan.self, from: data)
        DispatchQueue.main.async {
            fetching = false
            if let new = new {
                if fetchFailed >= 3 { log("the server answers again") }
                fetchFailed = 0
                try? data.write(to: file("plan.json"), options: .atomic)
                if new.written != plan?.written { took(new) }
            } else { fetchFailed += 1; if fetchFailed == 3 { log("no plan from the server") } }
        }
    }
}

signal(SIGPIPE, SIG_IGN)
log("started version " + version + (testing ? " as a test" : ""))
NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: panel, queue: .main) { _ in
    if !placing && NSEvent.pressedMouseButtons != 0 { memory.right = panel.frame.maxX; memory.bottom = panel.frame.minY; remember() }
}
NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in place() }
show()
Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
    fetch()
    if fresh(plan) != wasFresh { wasFresh.toggle(); show() }      // no card from an old plan
    tick()
}
app.run()
