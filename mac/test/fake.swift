// A made-up OpenBot sidebar, to check sidebar-pins.swift without OpenBot and without the Accessibility switch (a program may
// always look at itself). Built by build.sh with -D SELFTEST, never part of the real app. selftest.sh runs it in four parts at once.
// It behaves like the real one where it matters: a closed folder hides its rows, rows are drawn again shortly after a folder
// opens, the menu comes a moment after it was asked for, a press on a folder closes an open menu and takes the cursor along,
// and a menu that closes gives the cursor back to what had it before.
import Cocoa

var fakeInSight = true, fakeMicrophone = false
var keyAt = 0.0, clickAt = 0.0, rightAt = 0.0, moveAt = 0.0      // the user's last touches, clickAt with the left button; a time in the future: again and again until then
func fakeIdle(_ by: Touch) -> Double {
    let t = now(), key = min(t, keyAt), right = min(t, rightAt), click = max(right, min(t, clickAt))
    switch by {
    case .key: return t - key
    case .right: return t - right
    case .click: return t - click
    case .any: return t - max(key, click, min(t, moveAt))
    }
}

final class Node: NSAccessibilityElement {
    var role = NSAccessibility.Role.group, name = "", below = [Node](), open: Bool?, on: Bool?, hasCursor = false
    var pressed: (() -> Void)?, asked: (() -> Void)?, focused: (() -> Void)?, slow: (() -> Void)?
    convenience init(_ role: NSAccessibility.Role, _ name: String, _ below: [Node] = []) {
        self.init(); self.role = role; self.name = name; self.below = below
        for b in below { b.setAccessibilityParent(self) }
    }
    override func accessibilityRole() -> NSAccessibility.Role? { role }
    override func accessibilityLabel() -> String? { name }
    override func accessibilityChildren() -> [Any]? { slow?(); return below }
    override func isAccessibilityExpanded() -> Bool { open ?? false }
    override func isAccessibilityFocused() -> Bool { hasCursor }
    override func accessibilityValue() -> Any? { on.map { $0 ? 1 : 0 } }
    override func accessibilityPerformPress() -> Bool { pressed?(); return pressed != nil }
    override func accessibilityPerformShowMenu() -> Bool { asked?(); return asked != nil }
    override func setAccessibilityFocused(_ yes: Bool) { if yes { focused?() } }
    override func isAccessibilitySelectorAllowed(_ s: Selector) -> Bool {
        if s == #selector(isAccessibilityExpanded) { return open != nil }
        if s == #selector(accessibilityPerformPress) { return pressed != nil }
        if s == #selector(accessibilityPerformShowMenu) { return asked != nil }
        return super.isAccessibilitySelectorAllowed(s)
    }
}

final class World {      // everything here runs on the main thread
    struct Chat { let kind, name, title: String; let folder: String; var pinned = false }
    var chats = [Chat(kind: "channel", name: "Website", title: "", folder: "Channels"),
                 Chat(kind: "channel", name: "Team", title: "", folder: "Channels", pinned: true),
                 Chat(kind: "agent", name: "Chiori", title: "Character design", folder: "Genshin agents / Design team"),
                 Chat(kind: "agent", name: "Nilou", title: "Animation", folder: "Genshin agents / Design team"),
                 Chat(kind: "agent", name: "Max", title: "", folder: "Unassigned")]
    var folders = [("Channels", ""), ("Genshin agents", ""), ("Genshin agents / Design team", "Genshin agents"), ("Unassigned", "")]
    var open: Set<String> = [], server = "Example Server", sidebar = true, tab = "All"
    var menuDelay: Double? = 0.3, menuWords = ["New thread", "Pin", "Mark read", "Delete"], menuStays = false
    var numbers = true      // rows and menus carry OpenBot's numbers
    var redraw = 0.4, twice = 0.0      // when the rows of a folder just opened are drawn again, and for how long they are there twice
    var hangs = 0.0      // until then the row of the last chat keeps every question waiting longer than the helper does
    var wanted = true, speaking = false      // what the helper hears when it asks whether it still has to happen, and whether the user dictates
    var menu: Node?, byUser = false, openings = 0, doubled = false, cursor = "message box", cursorBefore = "", pressed = [String](), generation = 0
    var loss = 0.0      // how long after a press on a folder the cursor goes along
    var start = 0.0, askedFrom = "", inBox = false, stole = false      // when the job began, where the cursor was when the menu was asked for, whether
    // the user clicked into the message box, and whether the helper moved the cursor after a click of the user
    var onStart: (() -> Void)?      // right after the job was chosen, before the first look at OpenBot
    var onFolder: () -> Void = {}, onAsk: () -> Void = {}, onMenu: () -> Void = {}
    let view = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 400))
    let pages = Node(.group, "Pages"), navigation = Node(.group, "Agent navigation"), box = Node(.textArea, "Message Max in this thread")
    lazy var conversation = Node(.group, "Conversation", [Node(.staticText, "words"), Node(.group, "", [box])])

    func draw() {      // new rows and folders every time, as in OpenBot; the old ones do nothing any more
        generation += 1
        let g = generation
        func act(_ f: @escaping () -> Void) -> () -> Void { { [unowned self] in if self.generation == g { f() } } }
        func node(_ i: Int) -> Node {
            let c = chats[i]
            let label = c.name + (c.pinned ? ", pinned \(c.kind)" : c.title.isEmpty ? "" : ", " + c.title) + ". last words"
            let n = Node(.checkBox, label); n.on = false
            if numbers { n.setAccessibilityIdentifier("contextmenu-cl-\(i + 1)-trigger") }
            n.pressed = act { self.pressed.append("row " + c.name) }
            n.asked = act { self.ask(c) }
            if i == chats.count - 1 { n.slow = { [weak self] in Thread.sleep(forTimeInterval: max(0, min(1.7, (self?.hangs ?? 0) - now()))) } }
            return n
        }
        var list = [Node(.tabGroup, "Chat tabs", ["All", "Unread 2 unread"].map { t in let n = Node(.radioButton, t); n.on = t.hasPrefix(tab); return n })]
        list += chats.indices.filter { chats[$0].pinned }.map(node)
        let thread = Node(.button, "Channels 14:05")      // a thread below a chat, with the name of a folder
        thread.pressed = act { self.pressed.append("a thread") }
        list.append(thread)
        for (name, parent) in folders where parent.isEmpty || open.contains(parent) {
            let h = Node(.button, name + (open.contains(name) ? "" : " 3 chats 1 unread")); h.open = open.contains(name)
            h.pressed = act {
                self.pressed.append(self.byUser ? "a folder while the user's menu was open" : name)
                self.menu = nil; self.byUser = false
                if self.loss == 0 { self.cursor = name } else { DispatchQueue.main.asyncAfter(deadline: .now() + self.loss) { self.cursor = name; self.draw() } }
                if self.open.remove(name) == nil {
                    self.open.insert(name); self.doubled = self.twice > 0
                    DispatchQueue.main.asyncAfter(deadline: .now() + self.redraw) { self.draw() }
                    DispatchQueue.main.asyncAfter(deadline: .now() + self.twice) { if self.doubled { self.doubled = false; self.draw() } }
                }
                self.draw(); self.onFolder()
            }
            list.append(h)
            let inside = chats.indices.filter { !chats[$0].pinned && chats[$0].folder == name }
            if open.contains(name) { list += (doubled ? inside + inside : inside).map(node) }
        }
        box.focused = { [unowned self] in
            if fakeIdle(.click) < now() - self.start { self.stole = true }
            if self.byUser { self.pressed.append("the message box while the user's menu was open") }      // that menu would close
            self.cursor = "message box"; self.draw()
        }
        box.hasCursor = cursor == "message box"
        pages.below = [Node(.popUpButton, "Open server menu for " + server)]; navigation.below = sidebar ? list : []
        for n in list { n.setAccessibilityParent(navigation) }
        var all = sidebar ? [pages, navigation, conversation] : [pages, conversation]
        if let m = menu { all.append(m) }
        for n in all { n.setAccessibilityParent(view) }
        view.setAccessibilityChildren(all)
        NSApp.setAccessibilityApplicationFocusedUIElement(cursor == "message box" ? box : list.first { $0.name.hasPrefix(cursor) } ?? view)
    }
    func openMenu(_ c: Chat, owner: Bool) {      // stays the same one while the rows are drawn again; the next one has another number
        if menu == nil { cursorBefore = cursor }
        openings += 1
        let mark = openings, i = chats.firstIndex { $0.name == c.name }!
        let m = Node(.menu, c.kind == "agent" ? "Agent actions" : "Channel actions", menuWords.map { w in
            let word = w == "Pin" && c.pinned ? "Unpin" : w, n = Node(.menuItem, word)
            n.pressed = { [unowned self] in
                if self.menu == nil || self.openings != mark { return }      // of a menu that is closed
                self.pressed.append(owner ? word + " in the user's menu" : word)
                if !self.menuStays { self.closeMenu() }
                if word == "Pin" || word == "Unpin" { self.chats[i].pinned = word == "Pin" }
                self.draw()
            }
            return n
        })
        if numbers { m.setAccessibilityIdentifier("contextmenu-cl-\(i + 1)-content-cl-\(90 + mark)") }
        menu = m; byUser = owner; cursor = "menu"; draw()
    }
    func closeMenu() { menu = nil; byUser = false; cursor = cursorBefore }
    func ask(_ c: Chat) {
        pressed.append("menu of " + c.name); askedFrom = cursor
        onAsk()
        guard let d = menuDelay else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + d) {
            if self.byUser { return }      // only one menu at a time
            self.openMenu(c, owner: false); self.onMenu()
        }
    }
    func userClicksIntoTheBox() { clickAt = now(); inBox = true; cursor = "message box"; draw() }
    func userLooksAt(_ name: String) {      // the user opens this chat's menu, and closes it after a while
        openMenu(chats.first { $0.name == name }!, owner: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.2) { if self.byUser { self.closeMenu(); self.draw() } }
    }
}

func decisions() -> [(String, String, String)] {      // what is checked, what came out, what is right
    let t = now()
    func chat(_ name: String, quiet: Double? = nil, key: String? = nil, folder: String = "Channels") -> Item {
        Item(key: key ?? name, kind: "channel", name: name, folders: [folder], quiet: quiet, html: nil)
    }
    func plan(_ pin: [Item], _ close: [Item] = [], age: Double = 30) -> Plan {
        Plan(written: t - age, server: "", pinned: [], pin: pin, close: close, calm: nil, settle: nil, patience: nil)
    }
    func clicked(_ i: Item, close: Bool = true, ago: Double = 2, done: Bool = false, changed: Double? = nil) -> Memory {
        var m = Memory()
        m.answers[i.key] = Answer(quiet: i.quiet ?? 0, close: close, at: t - ago, done: done, item: i)
        if let c = changed { m.changed[i.key] = t - c }
        return m
    }
    func next(_ p: Plan, _ m: Memory = Memory(), _ tries: [String: Try] = [:], still: Double = 100, microphone: Bool = false) -> String {
        guard let j = nextJob(p, m, tries, pause: 10, microphone: { microphone }, calm: { $0 <= still }) else { return "nothing" }
        return (j.pin ? "pin " : "unpin ") + j.item.name + (j.alone ? "" : " at once")
    }
    func names(_ items: [Item]) -> String { items.map { $0.name }.joined(separator: " ") }
    func ends(_ m: Memory, _ p: Plan) -> String { names(lapsed(m, p).map { $0.item }) }
    func failed(_ i: Item, _ wait: Double) -> [String: Try] { [i.key: Try(count: 1, next: t + wait, name: i.name, folders: i.folders)] }
    let a = chat("A"), b = chat("B", quiet: 500), c = chat("C"), later = chat("B", quiet: 900), renamed = chat("New", quiet: 500, key: "B")
    let closing = Job(item: b, pin: false, at: t - 2, from: t - 2, alone: false), pinning = Job(item: a, pin: true, at: 0, from: t, alone: true)
    var pinned = Memory(); pinned.changed["A"] = t - 10
    var out = [(String, String, String)]()
    func add(_ what: String, _ got: String, _ right: String) { out.append((what, got, right)) }
    func answer(_ e: AXError) -> String { var code = e.rawValue; return AXValueCreate(.axError, &code).map { "\(unanswered($0))" } ?? "none" }
    func from(_ p: Plan, _ m: Memory, _ calm: () -> Bool = { true }) -> Double { nextJob(p, m, [:], pause: 10, microphone: { false }, calm: { _ in calm() })?.from ?? 0 }
    keyAt = 0; clickAt = 0; rightAt = 0; moveAt = 0

    add("a chat to pin", next(plan([a])), "pin A")
    add("a plan of 16 minutes ago", next(plan([a], [b], age: 960), clicked(b)), "nothing")
    add("the Mac is in use", next(plan([a]), still: 5), "nothing")
    add("pinned after the plan was written", next(plan([a]), pinned), "nothing")
    add("pinned before the plan was written", next(plan([a], age: 5), pinned), "pin A")
    add("Close goes first, with the hand on the mouse", next(plan([a], [b]), clicked(b), still: 0), "unpin B at once")
    add("Close during dictation", next(plan([a], [b]), clicked(b), still: 0, microphone: true), "nothing")
    add("Close a minute ago, the Mac is in use", next(plan([a], [b]), clicked(b, ago: 60), still: 0), "nothing")
    add("Close a minute ago, the Mac is quiet", next(plan([a], [b]), clicked(b, ago: 60)), "unpin B")
    add("Close, then something new there", next(plan([], [later]), clicked(b)), "nothing")
    add("... and it lapses", ends(clicked(b), plan([], [later])), "B")
    add("Close, then new work there", next(plan([chat("B")]), clicked(b)), "nothing")
    add("... and it lapses", ends(clicked(b), plan([chat("B")])), "B")
    add("Close and nothing new stays", ends(clicked(b), plan([a], [b])), "")
    add("Close that was carried out stays", ends(clicked(b, done: true), plan([a])), "")
    add("Close, then a new name", next(plan([], [renamed]), clicked(b), still: 0), "unpin New at once")
    add("a chat that failed holds up no other", next(plan([a, c]), Memory(), failed(a, 60)), "pin C")
    add("a chat that failed is tried again", next(plan([a, c]), Memory(), failed(a, -1)), "pin A")
    add("a Close that failed holds up no pin", next(plan([a], [b]), clicked(b), failed(b, 5)), "pin A")
    add("Keep pins and unpins nothing", next(plan([], [b]), clicked(b, close: false, done: true)), "nothing")
    add("still wanted: Close", "\(wanted(closing, plan([], [b]), clicked(b)))", "true")
    add("not after something new", "\(wanted(closing, plan([], [later]), clicked(b)))", "false")
    add("not under a new name", "\(wanted(closing, plan([], [renamed]), clicked(b)))", "false")
    add("not after Keep", "\(wanted(closing, plan([], [b]), clicked(b, close: false, done: true)))", "false")
    add("not for an earlier click", "\(wanted(closing, plan([], [b]), clicked(b, ago: 1)))", "false")
    add("not with an old plan", "\(wanted(closing, plan([], [b], age: 960), clicked(b)))", "false")
    add("not without a plan", "\(wanted(pinning, nil, Memory()))", "false")
    add("still wanted: Pin", "\(wanted(pinning, plan([c, a]), Memory()))", "true")
    add("not when it left the plan", "\(wanted(pinning, plan([c]), Memory()))", "false")
    add("failed tries stay", "\(kept(failed(a, 60), plan([a])).count)", "1")
    add("... not when it left the plan", "\(kept(failed(a, 60), plan([c])).count)", "0")
    add("... not when it moved", "\(kept(failed(a, 60), plan([chat("A", folder: "Team")])).count)", "0")
    add("... not under a new name", "\(kept(failed(a, 60), plan([chat("New", key: "A")])).count)", "0")
    add("pauses after a failed pin", "\([1, 2, 3, 6, 9].map { pauseAfter($0, pin: true) })", "[60.0, 300.0, 900.0, 86400.0, 86400.0]")
    add("pauses after a failed Close", "\([1, 2, 3, 4, 5].map { pauseAfter($0, pin: false) })", "[5.0, 30.0, 5.0, 5.0, 30.0]")
    add("a card that is due", names(asks(plan([], [b]), Memory())), "B")
    add("no card from an old plan", names(asks(plan([], [b], age: 960), Memory())), "")
    add("no card while Close waits", names(asks(plan([], [b]), clicked(b))), "")
    add("no card after Keep", names(asks(plan([], [b]), clicked(b, close: false, done: true))), "")
    add("a card after Keep and new work", names(asks(plan([], [later]), clicked(b, close: false, done: true))), "B")
    add("no card right after the unpin", names(asks(plan([], [b]), clicked(b, done: true, changed: 40))), "")
    add("a card when it is still at the top", names(asks(plan([], [b]), clicked(b, done: true, changed: 60))), "B")
    add("three cards at most", names(asks(plan([], ["D", "E", "F", "G"].map { chat($0, quiet: 1) }), Memory())), "D E F")
    add("its own menu", "\(isMenu("contextmenu-cl-5-content-cl-9", of: "contextmenu-cl-5-trigger") as Any)", "Optional(true)")
    add("the menu of another row", "\(isMenu("contextmenu-cl-55-content-cl-9", of: "contextmenu-cl-5-trigger") as Any)", "Optional(false)")
    add("a menu without a number", "\(isMenu("", of: "contextmenu-cl-5-trigger") as Any)", "nil")
    add("a row that did not answer", answer(.cannotComplete), "true")
    add("a row that is gone", answer(.invalidUIElement), "true")
    add("a row without a title", answer(.noValue), "false")
    add("a row with a title", "\(unanswered("Team" as NSString))", "false")
    var quietAt = 0.0
    let since = from(plan([a]), Memory()) { quietAt = now(); Thread.sleep(forTimeInterval: 0.01); return true }
    add("for a pin the user's touches count from before the Mac was found quiet", "\(since >= t && since <= quietAt)", "true")
    add("right after Close they count from the click", "\(from(plan([], [b]), clicked(b)) == t - 2)", "true")
    add("a minute after Close they count from now", "\(from(plan([], [b]), clicked(b, ago: 60)) >= t)", "true")
    add("no dictation", "\(speaking())", "false")
    fakeMicrophone = true; voice = (t - 700, t - 60)
    add("dictation, and nobody looked for a minute", "\(speaking())", "true")
    voice = (t - 700, t - 1)
    add("a call of more than ten minutes", "\(speaking())", "false")
    fakeMicrophone = false; voice = (0, 0)
    keyAt = t - 1
    add("Close, then the user types", next(plan([a], [b]), clicked(b), still: 0.9), "nothing")
    keyAt = t - 3
    add("Owner typed before Close", next(plan([a], [b]), clicked(b), still: 0), "unpin B at once")
    keyAt = 0
    return out
}

func selfTest() -> Never {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let window = NSWindow(contentRect: NSRect(x: -4000, y: 200, width: 400, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
    let website = Item(key: "channel:1", kind: "channel", name: "Website", folders: ["Channels"], quiet: nil, html: nil)
    let chiori = Item(key: "agent:2", kind: "agent", name: "Chiori", folders: ["Genshin agents", "Genshin agents / Design team"], quiet: nil, html: nil)
    let max = Item(key: "agent:3", kind: "agent", name: "Max", folders: ["Unassigned"], quiet: nil, html: nil)
    let team = Item(key: "channel:4", kind: "channel", name: "Team", folders: ["Channels"], quiet: 5, html: nil)
    let gone = Item(key: "agent:5", kind: "agent", name: "Nobody", folders: ["Unassigned"], quiet: nil, html: nil)
    let lost = Item(key: "agent:6", kind: "agent", name: "Nobody", folders: ["No such folder"], quiet: nil, html: nil)
    let stray = Item(key: "channel:4", kind: "channel", name: "Team", folders: ["No such folder"], quiet: 5, html: nil)
    let twin = Item(key: "agent:7", kind: "agent", name: "Website", folders: ["Channels"], quiet: nil, html: nil)
    // name, chat, pin or unpin, what is special, the outcome to expect, whether the chat is at the top afterwards
    typealias Case = (String, Item, Bool, (World) -> Void, String, Bool)
    let cases: [Case] = [
        ("channel, folder open", website, true, { $0.open = ["Channels"] }, "done in", true),
        ("channel, folder closed", website, true, { _ in }, "done in", true),
        ("agent, two folders closed", chiori, true, { _ in }, "done in", true),
        ("agent, outer folder open", chiori, true, { $0.open = ["Genshin agents", "Channels"] }, "done in", true),
        ("agent without a folder", max, true, { _ in }, "done in", true),
        ("rows are drawn again late", chiori, true, { $0.redraw = 0.55 }, "done in", true),
        ("rows are there twice for a while", website, true, { $0.twice = 1.2 }, "done in", true),
        ("two rows with one name", max, true, { w in w.chats.append(w.chats[4]); w.open = ["Unassigned"] }, "failed more than one row", false),
        ("another folder with a longer name above", website, true, { $0.folders.insert(("Channels 2", ""), at: 0) }, "done in", true),
        ("rows and menus without numbers", chiori, true, { $0.numbers = false }, "done in", true),
        ("the cursor was in no text field", website, true, { $0.cursor = "a picture" }, "done in", true),
        ("menu late", chiori, true, { $0.menuDelay = 2 }, "done in", true),
        ("menu never opens", chiori, true, { $0.menuDelay = nil }, "failed its menu did not open", false),
        ("menu far too late, folders closed", chiori, true, { $0.menuDelay = 3.6 }, "failed its menu did not open", false),
        ("menu far too late, folder open", website, true, { $0.menuDelay = 3.6; $0.open = ["Channels"] }, "failed its menu did not open", false),
        ("menu stays open after Pin, folder closed", website, true, { $0.menuStays = true }, "done in", true),
        ("menu stays open after Pin, folder open", website, true, { $0.menuStays = true; $0.open = ["Channels"] }, "done in", true),
        ("menu without Pin, folders closed", chiori, true, { $0.menuWords = ["New thread", "Pin to top", "Delete"] }, "failed its menu has no Pin", false),
        ("menu without Pin, folder open", website, true, { $0.menuWords = ["New thread", "Delete"]; $0.open = ["Channels"] }, "failed its menu has no Pin", false),
        ("another kind of chat with this name", twin, true, { _ in }, "failed its menu has no Pin", false),
        ("unpin", team, false, { _ in }, "done in", false),
        ("unpin without numbers", team, false, { $0.numbers = false }, "done in", false),
        ("unpin, menu without Unpin", team, false, { $0.menuWords = ["New thread", "Delete"] }, "failed its menu has no Unpin", true),
        ("unpin, menu without Unpin, no header of its folder", stray, false, { $0.menuWords = ["New thread", "Delete"] }, "failed its menu has no Unpin", true),
        ("unpin, nothing to do", website, false, { $0.open = ["Channels"] }, "done is not at the top any more", false),
        ("unpin, not in the sidebar", chiori, false, { _ in }, "done is not at the top any more", false),
        ("pinned already", team, true, { _ in }, "done was so already", true),
        ("Settings instead of the sidebar", website, true, { $0.sidebar = false }, "wait OpenBot shows a page without the sidebar", false),
        ("another server", website, true, { $0.server = "OpenBot" }, "wait OpenBot shows another server", false),
        ("a server with a longer name", website, true, { $0.server = "Other Server" }, "wait OpenBot shows another server", false),
        ("the tab Unread", website, true, { $0.tab = "Unread" }, "wait the sidebar shows another tab", false),
        ("window covered", website, true, { _ in fakeInSight = false }, "wait OpenBot is covered", false),
        ("a menu is open before", website, true, { w in w.openMenu(w.chats[4], owner: true) }, "wait a menu is open", false),
        ("a second row with this name does not answer", max, true, { w in w.chats.append(w.chats[4]); w.open = ["Unassigned"]; w.hangs = .infinity }, "failed the sidebar could not", false),
        ("unpin, its own row does not answer", team, false, { w in w.chats.append(w.chats.remove(at: 1)); w.hangs = .infinity }, "failed the sidebar could not", true),
        ("OpenBot hangs for a moment", website, true, { $0.open = ["Unassigned"]; $0.hangs = now() + 2.5 }, "done in", true),
        ("Owner types before the first look, folders closed", chiori, true, { $0.onStart = { keyAt = now() } }, "wait the user came back", false),
        ("Owner moves the mouse before the first look, folder open", website, true, { $0.open = ["Channels"]; $0.onStart = { moveAt = now() } }, "wait the user came back", false),
        ("Owner right-clicks right after Close", team, false, { $0.onStart = { rightAt = now() } }, "wait the user came back", true),
        ("Owner dictates right after Close", team, false, { w in w.onStart = { w.speaking = true } }, "wait the microphone is on", true),
        ("Owner dictates at the folder", chiori, true, { w in w.onFolder = { w.speaking = true } }, "wait the microphone is on", false),
        ("Owner right-clicks another chat at the folder", chiori, true, { w in w.onFolder = { if w.openings == 0 { rightAt = now(); w.userLooksAt("Team") } } }, "wait a menu is open", false),
        ("Owner's other program opens a menu at the folder", chiori, true, { w in w.onFolder = { if w.openings == 0 { w.userLooksAt("Team") } } }, "wait a menu is open", false),
        ("Owner comes back at the folder", chiori, true, { $0.onFolder = { if moveAt == 0 { moveAt = now() } } }, "wait the user came back", false),
        ("Owner clicks into the message box at the folder", chiori, true, { w in w.onFolder = { if !w.inBox { w.userClicksIntoTheBox() } } }, "wait the user came back", false),
        ("the folder takes the cursor along a moment later", website, true, { $0.loss = 0.2 }, "done in", true),
        ("Owner moves the mouse at the menu", chiori, true, { $0.onMenu = { moveAt = now() } }, "done in", true),
        ("Owner presses a key at the menu", chiori, true, { $0.onMenu = { keyAt = now() } }, "done in", true),
        ("Owner goes to Settings at the folder", chiori, true, { w in w.onFolder = { w.sidebar = false; w.draw() } }, "wait OpenBot shows a page without the sidebar", false),
        ("Owner right-clicks another chat", chiori, true, { w in w.onAsk = { rightAt = now(); w.userLooksAt("Nilou") } }, "wait the user has a menu open", false),
        ("Owner right-clicks the same chat", chiori, true, { w in w.onAsk = { rightAt = now(); w.userLooksAt("Chiori") } }, "wait the user has a menu open", false),
        ("Owner right-clicks another chat, no numbers", chiori, true, { w in w.numbers = false; w.onAsk = { rightAt = now(); w.userLooksAt("Nilou") } }, "wait the user has a menu open", false),
        ("Owner opens another menu with a click, no numbers", chiori, true, { w in w.numbers = false; w.onAsk = { clickAt = now(); w.userLooksAt("Nilou") } }, "wait the user has a menu open", false),
        ("Owner opens another menu with a key, no numbers", chiori, true, { w in w.numbers = false; w.onAsk = { keyAt = now(); w.userLooksAt("Nilou") } }, "wait the user has a menu open", false),
        ("Owner closes the other menu with a click", website, true, { w in w.open = ["Channels"]; w.onAsk = { keyAt = now(); w.userLooksAt("Nilou"); DispatchQueue.main.asyncAfter(deadline: .now() + 4) { clickAt = now() } } }, "wait the user has a menu open", false),
        ("Owner right-clicks the same chat after Close", team, false, { w in w.onAsk = { rightAt = now(); w.userLooksAt("Team") } }, "wait the user has a menu open", true),
        ("Owner opens another menu without a click", chiori, true, { w in w.onAsk = { w.userLooksAt("Nilou") } }, "wait the user has a menu open", false),
        ("Owner types right after Close", team, false, { _ in keyAt = .infinity }, "wait the user came back", true),
        ("Owner moves and clicks right after Close", team, false, { _ in moveAt = .infinity; clickAt = .infinity }, "done in", false),
        ("Owner's Close has lapsed", team, false, { $0.wanted = false }, "wait it is not wanted any more", true),
        ("Owner's Close lapses at the menu", team, false, { w in w.onMenu = { w.wanted = false } }, "wait it is not wanted any more", true),
        ("a pin that is not wanted any more", chiori, true, { $0.wanted = false }, "wait it is not wanted any more", false),
        ("the row does not exist", gone, true, { _ in }, "failed its row is not in the sidebar", false),
        ("the folder does not exist", lost, true, { _ in }, "failed its folder \"No such folder\"", false),
    ]
    let early = ["wait OpenBot", "wait the sidebar", "wait a menu", "done was", "done is not", "failed more than one", "failed the sidebar could not"]      // decided before the first press
    let part = (option("--part") ?? "1/1").split(separator: "/").compactMap { Int($0) }      // 2/4: every fourth case, from the second one on
    window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]      // macOS shows a program only its windows on the desktop in front
    window.orderFrontRegardless()
    DispatchQueue.global().async {
        Thread.sleep(forTimeInterval: 0.5)
        let plan = Plan(written: now(), server: "Example Server", pinned: [], pin: [], close: [], calm: nil, settle: nil, patience: nil)
        var text = "", wrong = 0, count = 0
        func result(_ name: String, _ said: String, _ bad: [String]) {
            count += 1; wrong += bad.isEmpty ? 0 : 1
            text += "\(bad.isEmpty ? "ok   " : "WRONG") \(name): \(said) \(bad.joined(separator: "; "))\n"
        }
        let checks = decisions()
        if part[0] == 1 { for (name, got, right) in checks { result(name, got, got == right ? [] : ["expected \"\(right)\""]) } }
        for (n, (name, item, pin, prepare, expected, atTop)) in cases.enumerated() where n % part[1] == part[0] - 1 {
            let w = DispatchQueue.main.sync { () -> World in
                fakeInSight = true; keyAt = 0; clickAt = 0; rightAt = 0; moveAt = 0
                let w = World(); prepare(w)
                window.contentView = w.view; w.draw()
                return w
            }
            let before = w.open, menuBefore = w.menu != nil, wrote = w.cursor == "message box", nothing = !w.wanted || w.onStart != nil
            let start = now(), job = Job(item: item, pin: pin, at: 0, from: start, alone: pin)
            DispatchQueue.main.sync { w.start = start; w.onStart?() }
            let outcome = change(job, again: false, plan, wanted: { DispatchQueue.main.sync { w.wanted } }, speaking: { DispatchQueue.main.sync { w.speaking } })
            let took = now() - start
            Thread.sleep(forTimeInterval: 0.7)      // what comes late still counts
            if !menuBefore { _ = until(5) { () -> Bool? in let looking = DispatchQueue.main.sync { w.byUser }; return looking ? nil : true } }      // the user closes that menu soon
            DispatchQueue.main.sync {
                let said: String
                switch outcome { case .done(let t): said = "done " + t; case .wait(let t): said = "wait " + t; case .failed(let t): said = "failed " + t }
                var bad = [String]()
                if !said.hasPrefix(expected) { bad.append("expected \"\(expected)\"") }
                if (w.chats.first { $0.name == item.name }?.pinned ?? false) != atTop { bad.append(atTop ? "is not at the top" : "is at the top") }
                let folderNames = Set(w.folders.map { $0.0 }.filter { $0 != "Channels 2" })
                let back = w.speaking || Swift.max(keyAt, clickAt, rightAt) >= start      // then a folder that was opened stays open
                let right = back ? before.union(w.pressed.filter { folderNames.contains($0) }) : before
                if w.sidebar && w.open != right { bad.append("folders are now \(w.open.sorted()), expected \(right.sorted())") }
                if (w.menu != nil) != menuBefore { bad.append(menuBefore ? "closed the user's menu" : "a menu is still open") }
                let clicked = clickAt > 0 || rightAt > 0      // then the cursor is where the user put it
                if w.sidebar && !menuBefore && (!clicked || w.inBox) && (w.cursor == "message box") != wrote { bad.append("the cursor is in \(w.cursor)") }
                if w.stole { bad.append("moved the cursor after a click of the user") }
                if wrote && !w.askedFrom.isEmpty && w.askedFrom != "message box" { bad.append("the cursor was in \(w.askedFrom) when the menu was asked for") }
                let foreign = w.pressed.filter { !folderNames.contains($0) && $0 != "menu of " + item.name && $0 != (pin ? "Pin" : "Unpin") }
                if !foreign.isEmpty { bad.append("pressed \(foreign)") }
                let first = !name.hasPrefix("Owner") && early.contains { expected.hasPrefix($0) }
                if (nothing || first) && !w.pressed.isEmpty { bad.append("pressed \(w.pressed)") }
                result(name, said + " [\(String(format: "%.1f", took)) s]", bad)
            }
        }
        text += "\(count - wrong) of \(count) right, \(cases.count + checks.count) in all\n"
        try? text.write(toFile: option("--out") ?? "/tmp/sidebar-pins-test.txt", atomically: true, encoding: .utf8)
        exit(wrong == 0 ? 0 : 1)
    }
    app.run()
    exit(1)
}
