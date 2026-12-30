import Testing
import CoreGraphics
@testable import SwoopCore

func el(_ id: Int, _ role: String, _ label: String, subrole: String = "", placeholder: String = "", value: String = "",
        enabled: Bool = true) -> Element {
    Element(id: id, role: role, subrole: subrole, label: label, value: value, placeholder: placeholder,
            frame: CGRect(x: 10 * id, y: 20, width: 80, height: 24), enabled: enabled)
}

let directory: [Element] = [
    el(0, "AXButton", "Back"),
    el(1, "AXTextField", "", subrole: "AXSearchField", placeholder: "Search people"),
    el(2, "AXButton", "Add contact"),
    el(3, "AXButton", "Delete"),
    el(4, "AXStaticText", "Mira Okonjo"),
    el(5, "AXRow", "Theo Brandt Engineering"),
    el(6, "AXTextField", "Name"),
    el(7, "AXTextField", "Email"),
    el(8, "AXRadioButton", "Favorites", subrole: "AXTabButton"),
    el(9, "AXCheckBox", "Remember me"),
    el(10, "AXButton", "Send message"),
    el(11, "AXButton", "Settings", enabled: false),
]

func parser() -> InstantParser {
    let p = InstantParser()
    let apps = AppMatcher(names: ["Safari", "Google Chrome", "System Settings", "Mail", "Finder", "Visual Studio Code", "Directory", "Notes", "Microsoft Edge", "Microsoft Teams", "Spotify"])
    p.resolveApp = { apps.resolve($0) }
    return p
}

@Suite struct InstantTests {
    @Test func shortcuts() {
        let p = parser()
        #expect(p.parse("new tab") == [.press(["cmd", "t"])])
        #expect(p.parse("Please go back.") == [.press(["cmd", "["])])
        #expect(p.parse("zoom in") == [.press(["cmd", "="])])
        #expect(p.parse("press command shift T") == [.press(["shift", "cmd", "t"])])
        #expect(p.parse("hit enter") == [.press(["return"])])
        #expect(p.parse("press cmd+l") == [.press(["cmd", "l"])])
    }

    @Test func scrolling() {
        let p = parser()
        #expect(p.parse("scroll down", now: 0) == [.scroll(.down, 5)])
        #expect(p.parse("scroll up a lot", now: 1) == [.scroll(.up, 25)])
        #expect(p.parse("again", now: 2) == [.scroll(.up, 25)])
        #expect(p.parse("a little more", now: 3) == [.scroll(.up, 12)])
        #expect(p.parse("again", now: 100) == nil)
        #expect(p.parse("scroll down to the pricing section") == nil)
    }

    @Test func openApps() {
        let p = parser()
        #expect(p.parse("open safari") == [.open("Safari")])
        #expect(p.parse("launch chrome") == [.open("Google Chrome")])
        #expect(p.parse("open settings") == [.open("System Settings")])
        #expect(p.parse("switch to safary") == [.open("Safari")])
        #expect(p.parse("go to youtube dot com") == [.open("https://youtube.com")])
        #expect(p.parse("open the inbox") == [.openThing("inbox")])
    }

    @Test func clicksAndFocus() {
        let p = parser()
        #expect(p.parse("click the send button") == [.click(.label("send", .button), count: 1, right: false)])
        #expect(p.parse("press Add contact") == [.click(.label("Add contact", .any), count: 1, right: false)])
        #expect(p.parse("double click Mira") == [.click(.label("Mira", .any), count: 2, right: false)])
        #expect(p.parse("go to the email field") == [.focus(.label("email", .field))])
        #expect(p.parse("click the search bar") == [.focus(.label("search", .search))])
        #expect(p.parse("check remember me") == [.click(.label("remember me", .checkbox), count: 1, right: false)])
        #expect(p.parse("click") == [.click(.pointer, count: 1, right: false)])
    }

    @Test func typing() {
        let p = parser()
        #expect(p.parse("type hello world") == [.type("hello world", into: nil)])
        #expect(p.parse("type Sam into the name field") == [.type("Sam", into: .label("name", .field))])
        #expect(p.parse("type \"I live in the city\"") == [.type("I live in the city", into: nil)])
        #expect(p.parse("type hello and press enter") == [.type("hello", into: nil), .click(.label("send", .button), count: 1, right: false)])
        #expect(p.parse("type see you at 5 and send it") == [.type("see you at 5", into: nil), .click(.label("send", .button), count: 1, right: false)])
    }

    @Test func searching() {
        let p = parser()
        let s: [Command] = [.focus(.label("search", .search)), .type("Mira", into: nil), .press(["return"])]
        #expect(p.parse("search for Mira") == s)
        #expect(p.parse("find Mira in Directory") == [.open("Directory")] + s)
        #expect(p.parse("find pricing on this page") == [.press(["cmd", "f"]), .type("pricing", into: nil), .press(["return"])])
        #expect(p.parse("google best ramen in dubai") == [.open("https://www.google.com/search?q=best%20ramen%20in%20dubai")])
        #expect(p.parse("find the cheapest flight in March") == nil)
    }

    @Test func handsFreeClauses() {
        // While speaking, a clause followed by "then" / "and <verb>" is final.
        #expect(InstantParser.clauses("search for Theo then click") == ["search for Theo", "click"])
        #expect(InstantParser.clauses("open safari and new tab") == ["open safari", "new tab"])
        #expect(InstantParser.clauses("search for salt and pepper") == ["search for salt and pepper"])
    }

    @Test func chains() {
        let p = parser()
        #expect(p.parse("open safari then new tab and search for cats") ==
                [.open("Safari"), .press(["cmd", "t"]), .focus(.label("search", .search)), .type("cats", into: nil), .press(["return"])])
    }

    @Test func composeIsATask() {
        let p = parser()
        #expect(p.parse("type a message to Maya") == nil)
        #expect(p.parse("write an email to Sam about Friday") == nil)
        #expect(p.parse("type \"a message to Maya\"") == [.type("a message to Maya", into: nil)])
        #expect(p.parse("type hello") == [.type("hello", into: nil)])
        #expect(p.parse("write a new email to sam@example.com with subject hi") == nil)
        #expect(p.parse("type the reply to Mira") == nil)
    }

    @Test func draftsStartAndDiscard() {
        let p = parser()
        let discard: [Command] = [.click(.label("discard", .button), count: 1, right: false)]
        #expect(p.parse("Discard an email.") == discard)
        #expect(p.parse("discard this draft") == discard)
        #expect(p.parse("okay discard it") == discard)
        #expect(p.parse("delete the draft") == discard)
        #expect(p.parse("delete this email") != discard)   // a received email, not the draft
        #expect(p.parse("Type a new email") == [.press(["cmd", "n"])])
        #expect(p.parse("compose an email") == [.press(["cmd", "n"])])
        #expect(p.parse("new message") == [.press(["cmd", "n"])])
        #expect(p.parse("write a new email to Sam") == nil)
        #expect(p.parse("discard it and open mail") == discard + [.open("Mail")])
    }

    @Test func shortWordsMatchExactly() {
        let els = [el(1, "AXRow", "Sent"), el(2, "AXRow", "Inbox")]
        #expect(Grounder.best("send", hint: .button, in: els) == nil)
        #expect(Grounder.best("sent", hint: .any, in: els)?.element.id == 1)
    }

    @Test func media() {
        let p = parser()
        #expect(p.parse("turn down the volume") == [.media("volumedown", 2)])
        #expect(p.parse("volume up a lot") == [.media("volumeup", 5)])
        #expect(p.parse("mute") == [.media("mute", 1)])
        #expect(p.parse("mute the audio") == [.media("mute", 1)])
        #expect(p.parse("mute system audio") == [.media("mute", 1)])
        #expect(p.parse("close finder") == [.quit("Finder")])
        #expect(p.parse("close tab") == [.press(["cmd", "w"])])
        #expect(Risk.needsConfirm(Risk.label("Screen & System Audio Recording") ?? "", level: .money))
        #expect(p.parse("next song") == [.media("next", 1)])
        #expect(p.parse("make the screen brighter") == [.media("brightnessup", 2)])
    }

    @Test func sendIt() {
        let p = parser()
        #expect(p.parse("send it") == [.click(.label("send", .button), count: 1, right: false)])
        #expect(p.parse("open mailto:me@example.com?subject=Hi") == [.open("mailto:me@example.com?subject=hi")])
    }

    @Test func ordinalsAndChoices() {
        let p = parser()
        #expect(p.parse("select the second designing with AI") == [.click(.nth("designing with AI", .any, 2), count: 1, right: false)])
        #expect(p.parse("click designing with AI number 3") == [.click(.nth("designing with AI", .any, 3), count: 1, right: false)])
        #expect(p.parse("click the last download button") == [.click(.nth("download", .button, -1), count: 1, right: false)])
        #expect(p.parse("two") == [.choose(2)])
        #expect(p.parse("the third one") == [.choose(3)])
        #expect(p.parse("number 4") == [.choose(4)])
        #expect(p.parse("last one") == [.choose(-1)])
    }

    @Test func ties() {
        let els = [
            Element(id: 1, role: "AXRow", label: "Designing with AI", frame: CGRect(x: 300, y: 100, width: 200, height: 120)),
            Element(id: 2, role: "AXRow", label: "Designing with AI", frame: CGRect(x: 60, y: 100, width: 200, height: 120)),
            Element(id: 3, role: "AXRow", label: "Designing with AI", frame: CGRect(x: 60, y: 300, width: 200, height: 120)),
            Element(id: 4, role: "AXRow", label: "Designing with AI copy", frame: CGRect(x: 300, y: 300, width: 200, height: 120)),
        ]
        #expect(Grounder.ties("designing with ai", hint: .any, in: els).map(\.id) == [2, 1, 3])
        #expect(Grounder.nth("designing with ai", hint: .any, 2, in: els)?.id == 1)
        #expect(Grounder.ties("send", hint: .button, in: directory).count == 1)
    }

    @Test func windowLayouts() {
        let p = parser()
        #expect(p.parse("two windows side-by-side for Microsoft Edge") == [.windows(.sideBySide("Microsoft Edge"))])
        #expect(p.parse("two edge windows side by side") == [.windows(.sideBySide("Microsoft Edge"))])
        #expect(p.parse("put safari on the left and teams on the right") == [.windows(.split("safari", "teams", nil))])
        #expect(p.parse("spotify on the left and youtube on the right") == [.windows(.split("spotify", "youtube", nil))])
        #expect(p.parse("open spotify on the left tab of the windows that i open of microsoft edge and youtube on the right side") ==
                [.windows(.split("spotify", "youtube", "Microsoft Edge"))])
        #expect(p.parse("youtube on the right and spotify on the left") == [.windows(.split("spotify", "youtube", nil))])
        #expect(p.parse("put spotify on the left") == [.windows(.side("spotify", true))])
        #expect(p.parse("search for spotify on the left") == [.windows(.side("spotify", true))])
        #expect(p.parse("open edge in two windows") == [.windows(.sideBySide("Microsoft Edge"))])
        #expect(p.parse("click the left arrow") == [.click(.label("left arrow", .any), count: 1, right: false)])
        #expect(p.parse("side by side") == [.windows(.sideBySide(nil))])
        #expect(p.parse("snap left") == [.windows(.left)])
        #expect(p.parse("maximize") == [.windows(.maximize)])
        #expect(p.parse("draw a rectangle") == [.draw("rectangle")])
        #expect(p.parse("create a circle") == [.draw("circle")])
        #expect(p.parse("draw a cat") == nil)
        #expect(p.parse("find an empty space and draw rectangle") == [.draw("rectangle")])
    }

    @Test func pointing() {
        let p = parser()
        #expect(p.parse("where is the export button") == [.point(.label("export", .button), nil)])
        #expect(p.parse("show me where settings is") == [.point(.label("settings", .any), nil)])
        #expect(p.parse("point to Send") == [.point(.label("Send", .any), nil)])
        #expect(p.parse("where do I change my password and how") == nil)
    }

    @Test func modelTasks() {
        let p = parser()
        #expect(p.parse("what is on my screen") == nil)
        #expect(p.parse("reply to Anna saying I'll be late") == nil)
        #expect(p.parse("explain what this chart shows") == nil)
        // Dark mode is built in now, so this one no longer needs the model.
        #expect(p.parse("open the settings and turn on dark mode for me")?.last == .system("dark"))
    }

    @Test func drawingOnScreen() {
        let p = parser()
        #expect(p.parse("circle the export button") == [.ink(.circle, .label("export", .button), text: nil, color: nil)])
        #expect(p.parse("underline Send in red") == [.ink(.underline, .label("Send", .any), text: nil, color: "red")])
        #expect(p.parse("draw an arrow to the search field") == [.ink(.arrow, .label("search", .search), text: nil, color: nil)])
        #expect(p.parse("write nice work on the screen") == [.ink(.write, .pointer, text: "nice work", color: nil)])
        #expect(p.parse("erase that") == [.eraseOrClear])     // the drawings if any, else the text being typed
        #expect(p.parse("clear the screen") == [.erase])
        // Drawing a shape in a design app is still a shape.
        #expect(p.parse("draw a circle") == [.draw("circle")])
    }

    /// Phrases from a real hands-free session that misfired.
    @Test func fromTheField() {
        let p = parser()
        #expect(p.parse("open team") == [.open("Microsoft Teams")])
        #expect(p.parse("Select O") == nil)                         // one letter: a mishearing, never a click
        #expect(p.parse("Open to H") == nil)
        #expect(p.parse("open two new tabs") == [.press(["cmd", "t"]), .press(["cmd", "t"])])
        #expect(p.parse("open to new tabs") == [.press(["cmd", "t"]), .press(["cmd", "t"])])
        #expect(p.parse("open another new tab") == [.press(["cmd", "t"])])
        #expect(p.parse("open two Microsoft Edge tabs") == [.open("Microsoft Edge"), .press(["cmd", "t"]), .press(["cmd", "t"])])
        #expect(p.parse("Minimise this application") == [.windows(.hide(nil))])
        #expect(p.parse("Minimise") == [.windows(.minimize)])
        #expect(p.parse("maximise the first window") == [.windows(.maximize)])
        #expect(p.parse("make two separate windows for Microsoft Edge") == [.windows(.sideBySide("Microsoft Edge"))])
        #expect(p.parse("Delete the message") == [.clearText(nil)])
        #expect(p.parse("Erase the sentence") == [.clearText(nil)])
        #expect(p.parse("Erase search") == [.clearText(nil)])
        #expect(p.parse("erase that") == [.eraseOrClear])
        #expect(p.parse("erase the drawings") == [.erase])
        #expect(p.parse("Select the thing that I'm hovering on") == [.click(.pointer, count: 1, right: false)])
        #expect(p.parse("open what's under my mouse") == [.click(.pointer, count: 2, right: false)])
        #expect(p.parse("I don't want you to speak") == [.setting("talk", "off")])
        #expect(p.parse("What AI are you using") == [.about("model")])
        #expect(p.parse("Go to Downloads") == [.folder("downloads")])
        #expect(p.parse("go to documents") == [.folder("documents")])
        #expect(p.parse("Find my latest download") == [.files(.revealLatestDownload, "")])
        #expect(LineParser.parse("clear #5") == .clearText(.element(5)))
        #expect(p.parse("Open the first link") == [.click(.nth("", .link, 1), count: 1, right: false)])
        #expect(p.parse("click the second result") == [.click(.nth("", .link, 2), count: 1, right: false)])
        #expect(p.parse("open groq") == [.open("https://console.groq.com/keys")])
        #expect(p.parse("open Brock") == [.openThing("Brock")])
        #expect(p.parse("search for David Dobrik on YouTube") == [.open("https://www.youtube.com/results?search_query=David%20Dobrik")])
        #expect(p.parse("search for cats on google") == [.open("https://www.google.com/search?q=cats")])
        #expect(p.parse("search for David Dobrik on") == [.focus(.label("search", .search)), .type("David Dobrik", into: nil), .press(["return"])])
        #expect(p.parse("play the first video") == [.click(.nth("\u{1}video", .link, 1), count: 1, right: false)])
        #expect(p.parse("then play YouTube on the right side") == [.windows(.side("youtube", false))])
        #expect(p.parse("Pause the video Pause the video") == [.media("pause", 1)])
        #expect(p.parse("pause the video") == [.media("pause", 1)])
        #expect(p.parse("play the video") == [.media("resume", 1)])
        #expect(p.parse("next song") == [.media("next", 1)])
        #expect(p.parse("you actually search for David Dobrik inside YouTube") == [.open("https://www.youtube.com/results?search_query=David%20Dobrik")])
    }

    @Test func filesAndMac() {
        let p = parser()
        #expect(p.parse("search finder for invoices") == [.files(.search, "invoices")])
        #expect(p.parse("find the budget in finder") == [.files(.search, "the budget")])
        #expect(p.parse("show the gamification deck in finder") == [.files(.reveal, "gamification deck")])
        #expect(p.parse("open the gamification deck") == [.files(.open, "gamification deck")])
        #expect(p.parse("open my latest download") == [.files(.latestDownload, "")])
        #expect(p.parse("turn on dark mode") == [.system("dark")])
        #expect(p.parse("switch to light mode") == [.system("light")])
        #expect(p.parse("lock my screen") == [.system("lock")])
        #expect(p.parse("take a screenshot") == [.system("screenshot")])
        #expect(p.parse("open bluetooth settings") == [.system("settings:bluetooth")])
        #expect(p.parse("open wi-fi settings") == [.system("settings:wifi")])
        // Quick system commands can run beside a request in progress; ones that move focus cannot.
        #expect(Command.media("volumeup", 1).runsAlongside)
        #expect(Command.system("dark").runsAlongside)
        #expect(!Command.system("lock").runsAlongside)
        #expect(!Command.files(.open, "x").runsAlongside)
    }
}

@Suite struct GroundingTests {
    @Test func exactAndPartial() {
        #expect(Grounder.best("search", hint: .search, in: directory)?.element.id == 1)
        #expect(Grounder.best("add contact", hint: .any, in: directory)?.element.id == 2)
        #expect(Grounder.best("add", hint: .button, in: directory)?.element.id == 2)
        #expect(Grounder.best("send", hint: .button, in: directory)?.element.id == 10)
        #expect(Grounder.best("email", hint: .field, in: directory)?.element.id == 7)
        #expect(Grounder.best("favorites", hint: .tab, in: directory)?.element.id == 8)
        #expect(Grounder.best("theo", hint: .any, in: directory)?.element.id == 5)
    }

    @Test func speechSlips() {
        #expect(Grounder.best("mira okonjoh", hint: .any, in: directory)?.element.id == 4)
        #expect(Grounder.best("remember", hint: .checkbox, in: directory)?.element.id == 9)
    }

    @Test func rejectsWeakMatches() {
        #expect(Grounder.best("pricing", hint: .any, in: directory) == nil)
        #expect(Grounder.best("download report", hint: .button, in: directory) == nil)
    }

    @Test func accessoryButtonsLoseToTheirItem() {
        let els = [Element(id: 1, role: "AXGroup", label: "Quarterly planning review", frame: CGRect(x: 10, y: 10, width: 200, height: 30)),
                   Element(id: 2, role: "AXButton", label: "More options for Quarterly planning review", frame: CGRect(x: 220, y: 10, width: 20, height: 20))]
        #expect(Grounder.best("quarterly", hint: .any, in: els)?.element.id == 1)
        #expect(Grounder.best("more options for quarterly", hint: .any, in: els)?.element.id == 2)
    }

    @Test func longTitlesAndPlurals() {
        let els = [Element(id: 1, role: "AXGroup", label: "AI projects bento slide from deck", frame: CGRect(x: 10, y: 10, width: 300, height: 30)),
                   Element(id: 2, role: "AXGroup", label: "Momentum", frame: CGRect(x: 10, y: 50, width: 300, height: 30))]
        #expect(Grounder.best("ai project", hint: .any, in: els)?.element.id == 1)
    }

    @Test func partialNamesMustCoverHalf() {
        let els = [el(1, "AXButton", "Ravi"), el(2, "AXButton", "Compose")]
        #expect(Grounder.best("ravi hostel", hint: .any, in: els) == nil)
        #expect(Grounder.best("compose new", hint: .any, in: els)?.element.id == 2)
    }

    @Test func promptKeepsTheRelevant() {
        var els: [Element] = (0..<300).map { el($0, "AXStaticText", "Message \($0) in the history") }
        els.append(el(400, "AXTextArea", "", placeholder: "Type a message"))
        els.append(el(401, "AXButton", "Send"))
        els.append(el(402, "AXButton", "Send"))   // same place twice: kept once
        let kept = Prompt.relevant(els, task: "type a message and send it", limit: 20)
        #expect(kept.count == 20)
        #expect(kept.contains { $0.id == 400 })
        #expect(kept.filter { $0.label == "Send" }.count >= 1)
    }

    @Test func disabledLoses() {
        let els = directory + [el(12, "AXButton", "Settings")]
        #expect(Grounder.best("settings", hint: .button, in: els)?.element.id == 12)
    }
}

@Suite struct LineParserTests {
    @Test func lines() {
        #expect(LineParser.parse("click #12") == .click(.element(12), count: 1, right: false))
        #expect(LineParser.parse("double #3") == .click(.element(3), count: 2, right: false))
        #expect(LineParser.parse("right click #3") == .click(.element(3), count: 1, right: true))
        #expect(LineParser.parse("click 340 220") == .click(.point(340, 220), count: 1, right: false))
        #expect(LineParser.parse("type \"say \\\"hi\\\"\\n\"") == .type("say \"hi\"\n", into: nil))
        #expect(LineParser.parse("type #5 \"Mira\"") == .type("Mira", into: .element(5)))
        #expect(LineParser.parse("press cmd+shift+t") == .press(["shift", "cmd", "t"]))
        #expect(LineParser.parse("scroll down 8") == .scroll(.down, 8))
        #expect(LineParser.parse("open \"Safari\"") == .open("Safari"))
        #expect(LineParser.parse("wait 99999") == .wait(3000))
        #expect(LineParser.parse("done") == .done(nil))
        #expect(LineParser.parse("1. click #2") == .click(.element(2), count: 1, right: false))
        #expect(LineParser.parse("I will click the button and then send it") == nil)
        #expect(LineParser.parse("type #7 lunch at 1 is fine") == .type("lunch at 1 is fine", into: .element(7)))
        #expect(LineParser.parse("click Send") == .click(.label("Send", .any), count: 1, right: false))
        #expect(LineParser.parse("set #185 \"RSS Feeds\"") == .setValue(.element(185), "RSS Feeds"))
        #expect(LineParser.parse("drag 400 300 600 450") == .drag(.point(400, 300), .point(600, 450)))
        #expect(LineParser.parse("drag #3 to #9") == .drag(.element(3), .element(9)))
        #expect(LineParser.parse("point #7 \"Export here\"") == .point(.element(7), "Export here"))
        #expect(LineParser.parse("point 40 80") == .point(.point(40, 80), nil))
    }
}

@Suite struct InkLineTests {
    @Test func modelDrawingLines() {
        #expect(LineParser.parse("circle #12") == .ink(.circle, .element(12), text: nil, color: nil))
        #expect(LineParser.parse("circle #12 red") == .ink(.circle, .element(12), text: nil, color: "red"))
        #expect(LineParser.parse("arrow #4 \"Start here\"") == .ink(.arrow, .element(4), text: "Start here", color: nil))
        #expect(LineParser.parse("write 400 300 \"Nice\"") == .ink(.write, .point(400, 300), text: "Nice", color: nil))
        #expect(LineParser.parse("note #7 \"Your total is here\"") == .ink(.note, .element(7), text: "Your total is here", color: nil))
        #expect(LineParser.parse("write #3") == nil)       // nothing to write
        #expect(LineParser.parse("circle") == nil)         // nothing to circle
        #expect(LineParser.parse("erase") == .erase)
        #expect(LineParser.parse("file open \"Q3 budget\"") == .files(.open, "Q3 budget"))
        #expect(LineParser.parse("file latest") == .files(.latestDownload, ""))
        #expect(LineParser.parse("media volumedown 3") == .media("volumedown", 3))
        #expect(LineParser.parse("system dark") == .system("dark"))
        #expect(LineParser.parse("system settings bluetooth") == .system("settings:bluetooth"))
        #expect(LineParser.parse("system settings privacy") == nil)   // never privacy and security
    }
}

@Suite struct PlanTests {
    @Test func stepsAreCleaned() {
        #expect(Plan.steps(["1. open Microsoft Edge", "2) search for PewDiePie on YouTube", "- click the first video", "", "Step 4: play it"])
                == ["open Microsoft Edge", "search for PewDiePie on YouTube", "click the first video", "play it"])
    }

    @Test func whenToPlan() {
        let p = parser()
        // Depends on itself: plan it.
        #expect(Plan.isCompound("open YouTube on Microsoft Edge and search for the latest PewDiePie video and play it", parser: p))
        // Each part is a plain command and nothing refers back: just run them.
        #expect(!Plan.isCompound("open Safari and scroll down", parser: p))
        // One request: no plan.
        #expect(!Plan.isCompound("send hello to Akanksha", parser: p))
    }

    @Test func appKnowHow() {
        #expect(Playbooks.notes(app: "Microsoft Teams", context: "", request: "message Akanksha hello")?.contains("Type a message") == true)
        #expect(Playbooks.notes(app: "Notes", context: "", request: "type my password")?.contains("Documents") != true)
        #expect(Playbooks.notes(app: "Calculator", context: "", request: "add 2 and 2") == nil)
    }

    @Test func siteInABrowser() {
        #expect(parser().parse("open YouTube on Microsoft Edge") == [.open("Microsoft Edge"), .open("https://www.youtube.com")])
        // Cut off after "Microsoft", with other Microsoft apps installed.
        let p = InstantParser()
        let apps = AppMatcher(names: ["Microsoft Word", "Microsoft Excel", "Microsoft Edge", "Microsoft Teams"])
        p.resolveApp = { apps.resolve($0) }
        #expect(p.parse("open YouTube on Microsoft") == [.open("Microsoft Edge"), .open("https://www.youtube.com")])
    }

    @Test func fromTheRecordingRun() {
        let p = parser()
        #expect(p.parse("close this") == [.press(["cmd", "w"])])
        #expect(p.parse("Draw an arrow to the") == nil)                 // cut off: no target
        #expect(p.parse("circle the rectangle tool on Figma") == [.ink(.circle, .label("rectangle tool", .any), text: nil, color: nil)])
        #expect(p.parse("where is the rectangle tool on Figma") == [.point(.label("rectangle tool", .any), nil)])
        #expect(p.parse("erase hello") == [.eraseOrClear])
        #expect(p.parse("pause") == [.media("pause", 1)])
    }

    @Test func shapesWithASize() {
        let p = parser()
        #expect(p.parse("draw a 100x100 frame") == [.draw("frame 100x100")])
        #expect(p.parse("draw a 200 by 120 rectangle") == [.draw("rectangle 200x120")])
        #expect(p.parse("draw a rectangle 300 x 50") == [.draw("rectangle 300x50")])
        #expect(p.parse("draw an 80 pixel circle") == [.draw("circle 80x80")])
        #expect(p.parse("Draw a hundred by hundred rectangle on Figma") == [.draw("rectangle 100x100")])
        #expect(p.parse("draw a two hundred and fifty by eighty frame") == [.draw("frame 250x80")])
        #expect(p.parse("Hundred by hundred rectangle") == [.draw("rectangle 100x100")])
        #expect(p.parse("Join Arrow on the search box") == [.ink(.arrow, .label("search", .search), text: nil, color: nil)])
        #expect(p.parse("Joe a rectangle") == [.draw("rectangle")])
        #expect(p.parse("Draw an arrow on the") == nil)       // cut off: neither a shape nor a mark
        #expect(p.parse("draw an arrow on the search box") == [.ink(.arrow, .label("search", .search), text: nil, color: nil)])
        #expect(p.parse("draw a rectangle") == [.draw("rectangle")])
    }

    @Test func playThatVideo() {
        #expect(parser().parse("play that video") == [.media("resume", 1)])
        #expect(parser().parse("play the first") == [.click(.nth("\u{1}video", .link, 1), count: 1, right: false)])
        #expect(parser().parse("play the second one") == [.click(.nth("\u{1}video", .link, 2), count: 1, right: false)])
    }

    @Test func playAVideoMeansYouTube() {
        #expect(parser().parse("play the latest PewDiePie video") == [.open("https://www.youtube.com/results?search_query=PewDiePie&sp=CAI%253D"),
                                                                     .click(.nth("\u{1}video", .link, 1), count: 1, right: false)])
    }

    @Test func longSearchStaysInstant() {
        #expect(parser().parse("search for the latest PewDiePie video") == [.focus(.label("search", .search)), .type("the latest PewDiePie video", into: nil), .press(["return"])])
        #expect(parser().parse("search for the latest PewDiePie video on YouTube") == [.open("https://www.youtube.com/results?search_query=PewDiePie&sp=CAI%253D")])
    }

    @Test func newestFirstOnYouTube() {
        #expect(parser().parse("search for the latest PewDiePie video on YouTube") == [.open("https://www.youtube.com/results?search_query=PewDiePie&sp=CAI%253D")])
    }
}

@Suite struct StreamTests {
    @Test func sse() {
        #expect(SSE.decode(#"data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"click #1\n"}}"#) == .textDelta("click #1\n"))
        #expect(SSE.decode(#"data: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":3}}"#) == .outputTokens(3))
        #expect(SSE.decode(#"data: {"type":"message_delta","delta":{"stop_reason":"refusal"},"usage":{"output_tokens":0}}"#) == .stop("refusal"))
        #expect(SSE.decode(#"data: {"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":""}}"#) == .ignored)
        #expect(SSE.decode("event: ping") == nil)
    }

    @Test func lineBuffer() {
        var b = LineBuffer()
        #expect(b.feed("click #1\npress cm") == ["click #1"])
        #expect(b.feed("d+t\n\ndo") == ["press cmd+t"])
        #expect(b.flush() == "do")
    }
}

@Suite struct RiskTests {
    @Test func gate() {
        #expect(Risk.label("Send message") == "send")
        #expect(Risk.label("Delete") == "delete")
        #expect(Risk.label("Add contact") == nil)
        #expect(Risk.chord(["cmd", "q"]) == "quit")
        #expect(Risk.looksSecret("4111 1111 1111 1111"))
        #expect(!Risk.looksSecret("call me at 5"))
        #expect(Risk.needsConfirm("pay", level: .money))
        #expect(Risk.needsConfirm("empty trash", level: .money))
        #expect(!Risk.needsConfirm("send", level: .money))
        #expect(Risk.needsConfirm("send", level: .standard))
        #expect(Risk.label("Place order and pay") == "order" || Risk.label("Place order and pay") == "pay")
        #expect(Risk.pickerField("To Recipients"))
        #expect(Risk.pickerField("Add people"))
        #expect(!Risk.pickerField("Subject"))
        #expect(Risk.inventedAddresses("mail recipient@example.com now", allowed: "write to ravi") == ["recipient@example.com"])
        #expect(Risk.inventedAddresses("me@example.com", allowed: "email me@example.com hi").isEmpty)
        #expect(Risk.composer("Type a message"))
        #expect(Risk.composer("Reply to Sam"))
        #expect(!Risk.composer("Search people"))
        #expect(!Risk.composer("Notes"))
    }
}

@Suite struct NOCAPatternTests {
    let win = CGRect(x: 0, y: 25, width: 1200, height: 800)
    let field = CGRect(x: 100, y: 700, width: 600, height: 40)

    @Test func stampIgnoresCountersAndEdits() {
        #expect(Stamp(title: "Inbox (3)", window: win, focusRole: "AXTextArea", focus: field)
                == Stamp(title: "Inbox (12)", window: win.offsetBy(dx: 0.4, dy: 0), focusRole: "AXTextArea", focus: field))
        #expect(Stamp(title: "Notes \u{2014} Edited", window: win, focusRole: "", focus: nil).window
                == Stamp(title: "Notes", window: win, focusRole: "", focus: nil).window)
        // A draft taking focus, or a new window, is a different screen.
        #expect(Stamp(title: "Inbox", window: win, focusRole: "AXTable", focus: nil).focus
                != Stamp(title: "Inbox", window: win, focusRole: "AXTextField", focus: field).focus)
        #expect(Stamp(title: "Inbox", window: win, focusRole: "", focus: nil).window
                != Stamp(title: "Untitled message", window: win, focusRole: "", focus: nil).window)
    }

    @Test func onlyDuplicatingStepsAreTracked() {
        #expect(Ledger.key(.type("Hi Sam", into: nil), label: nil) == "type hi sam")
        #expect(Ledger.key(.click(.element(4), count: 1, right: false), label: "New Mail") == "click new mail")
        #expect(Ledger.key(.click(.element(4), count: 1, right: false), label: "Inbox") == nil)
        #expect(Ledger.key(.click(.element(4), count: 1, right: true), label: "New Mail") == nil)
        #expect(Ledger.key(.press(["cmd", "n"]), label: nil) == "press cmd+n")
        #expect(Ledger.key(.press(["tab"]), label: nil) == nil)
        #expect(Ledger.key(.press(["return"]), label: nil) == nil)          // equals in a calculator
        #expect(Ledger.key(.type("5", into: nil), label: nil) == nil)       // a keystroke, not a message
        #expect(Ledger.key(.type("1234", into: nil), label: nil) == nil)
        #expect(Ledger.key(.scroll(.down, 5), label: nil) == nil)
    }

    @Test func reconcileInsteadOfReplay() {
        var l = Ledger()
        let i = l.begin("click new mail", turn: 0, before: "A")
        l.finish(i, .uncertain)
        // Same turn: a deliberate repeat.
        #expect(l.check("click new mail", turn: 0, now: "B", shown: nil) == .run)
        // Next turn, the window changed after it: it worked, do not open a second draft.
        #expect(l.check("click new mail", turn: 1, now: "B", shown: nil) == .skip("already done, the window changed after it"))
        // Nothing changed: one more try, then stop.
        var m = Ledger()
        m.finish(m.begin("press cmd+n", turn: 0, before: "A"), .ok)
        #expect(m.check("press cmd+n", turn: 1, now: "A", shown: nil) == .run)
        #expect(m.check("press cmd+n", turn: 2, now: "A", shown: nil) == .skip("already tried twice"))
        // Typing: the field is the evidence.
        var t = Ledger()
        t.finish(t.begin("type my name is alex", turn: 0, before: "A"), .ok)
        #expect(t.check("type my name is alex", turn: 1, now: "B", shown: true) == .skip("already done, the field shows it"))
        #expect(t.check("type my name is alex", turn: 1, now: "B", shown: false) == .run)
        // A step that failed never ran: it may run again.
        var f = Ledger()
        f.finish(f.begin("click send", turn: 0, before: "A"), .failed)
        #expect(f.check("click send", turn: 1, now: "B", shown: nil) == .run)
        // Interrupted mid-flight counts as uncertain, settled by evidence.
        var g = Ledger()
        _ = g.begin("type hello", turn: 0, before: "A")
        #expect(g.check("type hello", turn: 1, now: "B", shown: true) == .skip("already done, the field shows it"))
    }
}

/// Screen answers (2026-12-29): questions answered on screen, memory, recap, answer labels.
@Suite struct ScreenAnswerTests {
    @Test func questionsAboutTheScreen() {
        #expect(Answer.isQuestion("How many subscribers does this channel have?"))
        #expect(Answer.isQuestion("what is the total on this invoice"))
        #expect(Answer.isQuestion("summarize this page"))
        #expect(Answer.isQuestion("is this flight refundable"))
        #expect(Answer.isQuestion("the price of the blue one?"))
        // "Where is X" stays with the instant pointer; requests are requests.
        #expect(!Answer.isQuestion("where is the share button"))
        #expect(!Answer.isQuestion("open YouTube in Edge"))
        #expect(!Answer.isQuestion("can you open mail"))
        #expect(!Answer.isQuestion("can you play the first video?"))
        #expect(Answer.isQuestion("can you see the total?"))
    }

    @Test func screenTextPutsTheAnswerIn() {
        var els: [Element] = (0..<400).map { el($0, "AXStaticText", "filler line \($0)") }
        els.append(Element(id: 900, role: "AXStaticText", label: "63M subscribers", frame: CGRect(x: 600, y: 300, width: 120, height: 18)))
        let s = Answer.screen(els, question: "how many subscribers does this channel have", limit: 50)
        #expect(s.contains("#900 text \"63M subscribers\""))
        #expect(s.split(separator: "\n").count == 50)
        // The model's answer line draws a box and a label on that element.
        #expect(LineParser.parse("label #900 \"63 million subscribers\"") == .ink(.label, .element(900), text: "63 million subscribers", color: nil))
    }

    @Test func memoryAndRecap() {
        let p = parser()
        #expect(p.parse("remember that my manager is Priya") == [.memory("add", "my manager is Priya")])
        #expect(p.parse("Please remember the demo is on Friday.") == [.memory("add", "the demo is on Friday")])
        #expect(p.parse("what do you remember") == [.memory("list", "")])
        #expect(p.parse("forget about Priya") == [.memory("forget", "Priya")])
        #expect(p.parse("forget everything") == [.memory("reset", "")])
        #expect(p.parse("what did you just do") == [.recap])
        // Not memory: "remember me" is a checkbox on screen.
        #expect(p.parse("click remember me") != [.memory("add", "me")])
    }
}

/// Eyes on demand (2026-12-29): when to look, and what to look for.
@Suite struct VisionPolicyTests {
    @Test func canvasApps() {
        #expect(VisionPolicy.isCanvas(app: "Figma", title: "Design file"))
        #expect(VisionPolicy.isCanvas(app: "Microsoft Edge", title: "Product Listing (web) – Figma | https://www.figma.com/design/x"))
        #expect(!VisionPolicy.isCanvas(app: "Microsoft Edge", title: "Dude Perfect - YouTube"))
        #expect(!VisionPolicy.isCanvas(app: "Mail", title: "Inbox"))
    }

    @Test func lookOnlyWhenTheTaskNeedsIt() {
        // Plenty to read and a plain question: no screenshot.
        #expect(!VisionPolicy.wanted(request: "how many subscribers does this channel have", app: "Microsoft Edge", title: "YouTube", labeled: 40))
        // About how things look, a canvas, or little to read: look.
        #expect(VisionPolicy.wanted(request: "which video shows a dog", app: "Microsoft Edge", title: "YouTube", labeled: 40))
        #expect(VisionPolicy.wanted(request: "what is the price of the first laptop", app: "Figma", title: "Devices", labeled: 40))
        #expect(VisionPolicy.wanted(request: "what does this say", app: "Game", title: "", labeled: 2))
        #expect(VisionPolicy.needsPicture("where is the red rectangle"))
        #expect(!VisionPolicy.needsPicture("what is the price of the first laptop"))
    }

    @Test func whereIsGoesToTheAnswerPath() {
        #expect(Answer.whereTarget("Where is the dark screen with the filters panel?") == "dark screen with the filters panel")
        #expect(Answer.whereTarget("where's the export button") == "export button")
        #expect(Answer.whereTarget("show me where the logo is") == "logo")
        #expect(Answer.whereTarget("open the export menu") == nil)
    }

    @Test func seekingWordsOnScreen() {
        #expect(VisionPolicy.seekWords("Huawei chip") == "huawei")
        #expect(VisionPolicy.seekWords("the 20% off tag") == "20 off")
        #expect(VisionPolicy.saysCannotSee("note \"I can't see that on screen\""))
        #expect(!VisionPolicy.saysCannotSee("label #12 \"63 million subscribers\""))
    }
}

/// From the live session (2026-12-29): sums, Calculator, a stray word before "can you".
@Suite struct LiveSessionFixTests {
    @Test func spokenSums() {
        #expect(Arith.parse("How much is 10 into 2?")?.display == "10 \u{00D7} 2 = 20")
        #expect(Arith.parse("How much is 10 into 2?")?.keys == "10*2=")
        #expect(Arith.parse("10 x 2 in calculator") == Arith.Sum(keys: "10*2=", display: "10 \u{00D7} 2 = 20", inCalculator: true))
        #expect(Arith.parse("what's fifteen percent of eighty")?.display == "15% of 80 = 12")
        #expect(Arith.parse("one hundred divided by four plus 3")?.display == "100 \u{00F7} 4 + 3 = 28")
        #expect(Arith.parse("10 by 2")?.display == "10 \u{00F7} 2 = 5")
        // The rest of a sum and "clear" only mean something with Calculator in front.
        #expect(Arith.parse("into two equals") == nil)
        #expect(Arith.parse("into two equals", calculatorFront: true)?.keys == "*2=")
        #expect(Arith.parse("clear everything") == nil)
        #expect(Arith.parse("clear everything", calculatorFront: true)?.keys == "\u{1b}")
        // Not sums.
        #expect(Arith.parse("open 2 tabs") == nil)
        #expect(Arith.parse("what is the time") == nil)
        #expect(Arith.parse("add 5 minutes") == nil)
        #expect(Arith.parse("1 2 3") == nil)
    }

    @Test func calculatorThroughTheParser() {
        let p = parser()
        p.frontApp = { "Calculator" }
        #expect(p.parse("how much is 10 into 2") == [.calc("10*2=", "10 \u{00D7} 2 = 20")])
        #expect(p.parse("into two equals") == [.calc("*2=", "")])
        #expect(p.parse("clear everything") == [.calc("\u{1b}", "")])
        let q = parser()
        q.frontApp = { "Safari" }
        #expect(q.parse("10 x 2 in calculator") == [.open("Calculator"), .calc("10*2=", "10 \u{00D7} 2 = 20")])
    }

    @Test func filesNotSites() {
        let p = parser()
        #expect(p.parse("open prescription.png") == [.files(.open, "prescription.png")])
        #expect(p.parse("show me Q3 plan.pptx") == [.files(.reveal, "Q3 plan.pptx")])
        #expect(p.parse("open homepage file") == [.files(.open, "homepage file")])
        #expect(p.parse("open youtube.com") != [.files(.open, "youtube.com")])
    }

    @Test func windowsAndTabs() {
        let p = parser()
        #expect(p.parse("select the left Microsoft Edge") == [.focusWindow("Microsoft Edge", true)])
        #expect(p.parse("switch to the right window") == [.focusWindow(nil, false)])
        #expect(p.parse("open two tabs of Microsoft Edge") == [.open("Microsoft Edge"), .press(["cmd", "t"]), .press(["cmd", "t"])])
        #expect(p.parse("open to Microsoft Edge") == [.windows(.sideBySide("Microsoft Edge"))])
        let close3 = p.parse("on the left Microsoft Edge can you close the first three tabs")
        #expect(close3?.first == .focusWindow("Microsoft Edge", true))
        #expect(close3?.count == 7)
        #expect(p.parse("close the last two tabs") == [.press(["cmd", "9"]), .press(["cmd", "w"]), .press(["cmd", "9"]), .press(["cmd", "w"])])
    }

    @Test func strayWordBeforeTheRequest() {
        #expect(InstantParser.clean("Perfect can you open up calculator please") == "open calculator")
        #expect(InstantParser.clean("okay so could you open mail") == "open mail")
    }
}

@Suite struct ChecklistTests {
    @Test func eachPlannedStepGetsACheck() {
        #expect(Expect.from("open Microsoft Edge") == .app("microsoft edge"))
        #expect(Expect.from("open youtube.com") == .site("youtube"))
        #expect(Expect.from("open YouTube in Microsoft Edge") == .site("youtube"))
        #expect(Expect.from("open en.wikipedia.org/wiki/Dubai") == .site("wikipedia"))
        #expect(Expect.from("search for the latest PewDiePie video on YouTube") == .search("pewdiepie"))
        #expect(Expect.from("search for Theo in Teams") == .search("theo"))
        #expect(Expect.from("search for cats") == .search("cats"))
        #expect(Expect.from("click the first video") == .video)
        #expect(Expect.from("play it") == .video)
        #expect(Expect.from("click the first link") == .changed)
        #expect(Expect.from("type \"see you at 5\"") == .typed("see you at 5"))
        #expect(Expect.from("message Mira \"hello\"") == .typed("hello"))
        #expect(Expect.from("send it") == .changed)
        #expect(Expect.from("scroll down") == .none)
        #expect(Expect.from("put Spotify on the left") == .none)
        #expect(Expect.from("pause the video") == .none)
        #expect(Expect.from("read the population of Dubai on the page") == .judge)
        #expect(Expect.from("open the first result") == .changed)
    }

    @Test func checksReadTheScreenNotTheAction() {
        let before = Seen(app: "Microsoft Edge", context: "New Tab | New Tab edge://newtab/")
        // Opening an app: only when it is in front.
        #expect(Expect.app("microsoft edge").holds(before: before, now: Seen(app: "Microsoft Edge")) != nil)
        #expect(Expect.app("teams").holds(before: before, now: Seen(app: "Microsoft Edge")) == nil)
        // A search: its words in the address or title.
        let results = Seen(app: "Microsoft Edge", context: "Dude Perfect - YouTube | https://www.youtube.com/results?search_query=dude+perfect")
        #expect(Expect.search("dude perfect").holds(before: before, now: results) != nil)
        #expect(Expect.search("pewdiepie").holds(before: before, now: results) == nil)
        // "Click the first video" that landed on the results page again is not a video.
        #expect(Expect.video.holds(before: results, now: results) == nil)
        let watch = Seen(app: "Microsoft Edge", context: "Dude Perfect - YouTube | https://www.youtube.com/watch?v=abc123")
        #expect(Expect.video.holds(before: results, now: watch) != nil)
        // Typing: the focused field shows the words.
        #expect(Expect.typed("see you at 5").holds(before: before, now: Seen(focused: "See you at 5")) != nil)
        #expect(Expect.typed("see you at 5").holds(before: before, now: Seen(focused: "")) == nil)
        // A click that changed nothing did not happen.
        #expect(Expect.changed.holds(before: before, now: before) == nil)
        #expect(Expect.site("youtube").holds(before: before, now: results) != nil)
    }

    @Test func theListRemembersAndReportsHonestly() {
        var list = Checklist(request: "open Calculator and multiply 1234 by 5678, then type the result in TextEdit",
                             steps: ["open Calculator", "multiply 1234 by 5678", "open TextEdit", "type the result"])
        list.start(0); list.finish(0, ok: true, evidence: "Calculator is in front")
        list.start(1); list.learn("1234 × 5678 = 7006652"); list.finish(1, ok: true, evidence: "the display shows 7006652")
        list.start(2)
        let note = list.note(for: 2)
        #expect(note.contains("1. open Calculator  [done (Calculator is in front)]"))
        #expect(note.contains("3. open TextEdit  [NOW]"))
        #expect(note.contains("4. type the result  [later]"))
        #expect(note.contains("Found so far: 1234 × 5678 = 7006652"))
        list.finish(2, ok: false, evidence: "Calculator is in front, not TextEdit")
        #expect(list.summary() == "Did 2 of 4. Task 3 (open TextEdit) didn\u{2019}t happen: Calculator is in front, not TextEdit")
        #expect(!list.finished)
        #expect(Checklist.usesEarlier("type the result"))
        #expect(Checklist.usesEarlier("paste the number from step 2"))
        #expect(!Checklist.usesEarlier("type \"see you at 5\""))
        #expect(Checklist.once("send it"))
        #expect(!Checklist.once("open Teams"))
    }

    @Test func theModelsVerdict() {
        let v = Check.parse(["yes", "why: the Calculator display shows 7006652", "found: 7006652"])
        #expect(v.ok == true && v.found == "7006652" && v.why.contains("7006652"))
        let n = Check.parse(["No.", "why: the results page is still showing", "found: none"])
        #expect(n.ok == false && n.found == nil)
        #expect(Check.parse(["maybe"]).ok == nil)
    }
}

@Suite struct ChecklistHonestyTests {
    @Test func uncheckedTasksAreNamedNotClaimed() {
        var list = Checklist(request: "open Figma and draw a rectangle", steps: ["open Figma", "draw a rectangle"])
        list.start(0); list.finish(0, ok: true, evidence: "Figma is in front")
        list.start(1); list.finish(1, ok: true, evidence: "couldn\u{2019}t check: a canvas", checked: false)
        #expect(list.finished)
        #expect(list.summary().contains("1 of them not checked"))
        #expect(!list.summary().contains("each checked"))
        #expect(Checklist.once("draw a rectangle"))
        #expect(Checklist.once("type the result from step 2"))
        #expect(!Checklist.once("search for cats"))
        #expect(!Checklist.once("click the first video"))
    }
}

@Suite struct ChecklistContentTests {
    @Test func aVideoMustBeWhatWasSearchedFor() {
        let list = Checklist(request: "open YouTube in Edge, search for Dude Perfect and play their latest video",
                             steps: ["open Microsoft Edge", "open youtube.com", "search for Dude Perfect on YouTube", "click the first video"])
        #expect(list.items[2].shows == "dude perfect")
        #expect(list.items[3].shows == "dude perfect")
        #expect(list.items[0].shows.isEmpty)
    }
}

@Suite struct LatestShelfTests {
    func at(_ id: Int, _ role: String, _ label: String, _ x: CGFloat, _ y: CGFloat, w: CGFloat = 300, h: CGFloat = 20) -> Element {
        Element(id: id, role: role, subrole: "", label: label, value: "", placeholder: "", frame: CGRect(x: x, y: y, width: w, height: h), enabled: true)
    }

    @Test func theFirstVideoUnderLatestFrom() {
        #expect(Shelf.wantsLatest("open YouTube, search for Dude Perfect and play their latest video"))
        #expect(!Shelf.wantsLatest("search for Dude Perfect and play the first video"))
        let els = [
            at(1, "AXLink", "Field Goal Speedrun 2 days ago 1.2M views", 900, 300),         // a side column, higher up
            at(2, "AXHeading", "Latest from Dude Perfect", 300, 480, w: 200, h: 24),
            at(3, "AXLink", "Overtime 53: AVENGERS EDITION 29 minutes", 420, 512),
            at(4, "AXLink", "Can We Find a Needle in a Haystack? 18 minutes", 420, 640),
            at(5, "AXLink", "Some fan upload 3 hours ago", 300, 1400),                       // far below the shelf
        ]
        let h = Shelf.heading(in: els, channel: "Dude Perfect")
        #expect(h?.id == 2)
        let videos = els.filter { $0.role == "AXLink" }
        // With the section's box read from the page.
        let boxed = Shelf.videos(videos, heading: h!, box: CGRect(x: 280, y: 470, width: 700, height: 400))
        #expect(boxed.map(\.id) == [3, 4])
        // Without it: just under the heading, in its column.
        let near = Shelf.videos(videos, heading: h!, box: nil)
        #expect(near.first?.id == 3)
        #expect(!near.contains { $0.id == 1 || $0.id == 5 })
        // Shorts are not the latest video.
        #expect(Shelf.heading(in: [at(9, "AXHeading", "Latest Shorts from Dude Perfect", 0, 0)]) == nil)
    }
}

@Suite struct WorkshopTests {
    let p = InstantParser()

    @Test func figjamStickies() {
        #expect(p.parse("add a sticky saying user research first") == [.sticky(["user research first"])])
        #expect(p.parse("add stickies: onboarding, pricing and support") == [.sticky(["onboarding", "pricing", "support"])])
        #expect(p.parse("sticky note: ideas for the home page") == [.sticky(["ideas for the home page"])])
        // One sticky keeps its commas.
        #expect(p.parse("add a sticky saying fast, simple, fun") == [.sticky(["fast, simple, fun"])])
    }

    @Test func notes() {
        #expect(p.parse("take a note that we pick option B") == [.note("add", "we pick option B")])
        #expect(p.parse("note down: budget is 40k") == [.note("add", "budget is 40k")])
        #expect(p.parse("start taking notes") == [.note("start", "")])
        #expect(p.parse("stop taking notes") == [.note("stop", "")])
        #expect(p.parse("show my notes") == [.note("show", "")])
    }

    @Test func screenSharing() {
        #expect(p.parse("share my screen") == [.share("screen")])
        #expect(p.parse("present my screen") == [.share("screen")])
        #expect(p.parse("share this window") == [.share("window")])
        #expect(p.parse("share my Figma window") == [.share("figma")])
        #expect(p.parse("stop sharing") == [.share("stop")])
        // Not a screen share.
        #expect(p.parse("share the link") != [.share("link")])
    }
}

@Suite struct ChoresTests {
    let p = InstantParser()

    @Test func finder() {
        #expect(p.parse("make a folder called Invoices on my desktop") == [.fileOp("mkdir", "desktop", ["Invoices"])])
        #expect(p.parse("make Invoices, Photos and Notes folders") == [.fileOp("mkdir", "", ["Invoices", "Photos", "Notes"])])
        #expect(p.parse("make folders called Q1 and Q2 in downloads") == [.fileOp("mkdir", "downloads", ["Q1", "Q2"])])
        #expect(p.parse("move the PDFs in downloads into Invoices") == [.fileOp("move", "downloads", ["pdfs", "Invoices"])])
        #expect(p.parse("put my screenshots on my desktop into a folder called Shots") == [.fileOp("move", "desktop", ["screenshots", "Shots"])])
        #expect(p.parse("tidy up my desktop") == [.fileOp("tidy", "desktop", [])])
        #expect(p.parse("sort my downloads by type") == [.fileOp("tidy", "downloads", [])])
        // A new tab is not a folder.
        #expect(p.parse("make a new tab") != [.fileOp("mkdir", "", ["a new tab"])])
    }

    @Test func shortcutsAskPaceWatch() {
        #expect(p.parse("run my Morning shortcut") == [.shortcut("Morning")])
        #expect(p.parse("run the shortcut called Log water") == [.shortcut("Log water")])
        #expect(p.parse("ask Gemini for three names for a coffee shop") == [.ask("Gemini", "three names for a coffee shop")])
        #expect(p.parse("ask Claude how to center a div") == [.ask("Claude", "how to center a div")])
        #expect(p.parse("go slower") == [.setting("pace", "deliberate")])
        #expect(p.parse("go faster") == [.setting("pace", "fast")])
        #expect(p.parse("tell me when Mira replies") == [.watch("Mira replies")])
        #expect(p.parse("stop watching") == [.watch("")])
        #expect(InstantParser.watchWords("Mira replies") == ["mira"])
        #expect(InstantParser.watchWords("a message from Sara") == ["sara"])
        #expect(InstantParser.watchesMessages("keep a lookout for new messages"))
        #expect(!InstantParser.watchesMessages("the export is done"))
    }
}

@Suite struct CloseAllTabsTests {
    func parser() -> InstantParser {
        var p = InstantParser()
        p.resolveApp = { n in ["microsoft edge": "Microsoft Edge", "edge": "Microsoft Edge", "chrome": "Google Chrome"][Norm.text(n)] }
        return p
    }

    @Test func closeEveryTabCountedNotGuessed() {
        let p = parser()
        #expect(p.parse("close all the tabs") == [.closeAllTabs(nil)])
        #expect(p.parse("close all the tabs on Microsoft Edge") == [.closeAllTabs("Microsoft Edge")])
        #expect(p.parse("Close all the times") == [.closeAllTabs(nil)])          // "tabs" heard as "times"
        #expect(p.parse("close all these tabs on Microsoft Edge") == [.closeAllTabs("Microsoft Edge")])
        #expect(p.parse("Cose Microsoft Edge tab") == [.open("Microsoft Edge"), .press(["cmd", "w"])])
    }
}

@Suite struct PointerTests {
    @Test func theThingUnderTheMouse() {
        let p = InstantParser()
        #expect(p.parse("close this tab") == [.hovered("close")])
        #expect(p.parse("open this") == [.hovered("open")])
        #expect(p.parse("copy this") == [.hovered("copy")])
        #expect(InstantParser.pointsAtSomething("what is this"))
        #expect(InstantParser.pointsAtSomething("how much does that cost"))
        #expect(!InstantParser.pointsAtSomething("how many subscribers does MKBHD have"))
    }
}

@Suite struct TalkTests {
    @Test func smallTalkGetsAReply() {
        let p = InstantParser()
        #expect(p.parse("can you hear me") == [.about("listening")])
        #expect(p.parse("Can you hear me?") == [.about("listening")])
        #expect(p.parse("hey swoop") == [.about("hello")])
        #expect(p.parse("thank you") == [.about("thanks")])
        #expect(p.parse("how are you") == [.about("howareyou")])
        #expect(p.parse("mic check") == [.about("test")])
        // Single words said to anyone else are not taken as talk to Swoop.
        #expect(p.parse("perfect") != [.about("praise")])
    }
}

@Suite struct SpotifyTests {
    @Test func theSongNotTheFillerWords() {
        #expect(InstantParser.songQuery("the song Starboy on Spotify") == "Starboy")
        #expect(InstantParser.songQuery("something by Drake") == "Drake")
        #expect(InstantParser.songQuery("we feel it") == "we feel it")
        var p = InstantParser()
        p.resolveApp = { n in Norm.text(n) == "spotify" ? "Spotify" : nil }
        #expect(p.parse("play the song Starboy on Spotify") == [.playSong("Starboy")])
        p.frontApp = { "Spotify" }
        #expect(p.parse("play the first video") == [.playSong("")])
    }
}

@Suite struct FigJamTests {
    @Test func figmaAndStickiesTheWayPeopleSayIt() {
        var p = InstantParser()
        p.resolveApp = { n in Norm.text(n).hasPrefix("figma") ? "Figma Beta" : nil }
        p.frontApp = { "Figma Beta" }
        #expect(p.parse("make a new FigJam file") == [.figmaNew("figjam")])
        #expect(p.parse("make a new exam file") == [.figmaNew("figjam")])          // FigJam as speech heard it
        #expect(p.parse("make a new fake file") == [.figmaNew("figjam")])
        #expect(p.parse("make a new file") == [.figmaNew("design")])              // Figma in front
        #expect(p.parse("make a post it here") == [.stickyHere("")])
        #expect(p.parse("bring a sticky note") == [.sticky([""])])
        #expect(p.parse("write hello inside of it") == [.type("hello", into: nil)])
        #expect(p.parse("write on the sticky note") == [.about("whatToWrite")])
        #expect(InstantParser.seeThenClick("on the right side you see fig jam click on it") == "fig jam")
    }
}

@Suite struct ModelLineTests {
    @Test func aMarkNumberIsWhereNotWhat() {
        #expect(LineParser.parse("type 178 \"new file\"") == .type("new file", into: .element(178)))
        #expect(LineParser.parse("type #12 \"hello\"") == .type("hello", into: .element(12)))
        #expect(LineParser.parse("type \"call me at 5\"") == .type("call me at 5", into: nil))
    }
}

@Suite struct FigJamToolTests {
    @Test func everyToolByVoice() {
        var p = InstantParser()
        p.frontApp = { "Figma Beta" }
        #expect(p.parse("use the marker") == [.figjam("tool", ["marker"])])
        #expect(p.parse("select the hand tool") == [.figjam("tool", ["hand tool"])])
        #expect(p.parse("add a circle") == [.figjam("shape", ["Ellipse"])])
        #expect(p.parse("draw a diamond saying decide") == [.figjam("shape", ["Diamond", "decide"])])
        #expect(p.parse("add text saying Q1 goals") == [.figjam("text", ["Q1 goals"])])
        #expect(p.parse("add a section called Research") == [.figjam("section", ["Research"])])
        #expect(p.parse("add a table") == [.figjam("table", [])])
        #expect(p.parse("connect onboarding to pricing") == [.figjam("connect", ["onboarding", "pricing"])])
        #expect(p.parse("stamp a thumbs up on pricing") == [.figjam("stamp", ["Thumbs up", "pricing"])])
        #expect(p.parse("comment looks good on support") == [.figjam("comment", ["looks good", "support"])])
    }
}

@Suite struct SoundShapeTests {
    /// A made-up close: a loud hit that decays, then near silence.
    func close(_ sr: Double) -> [Float] {
        (0..<Int(sr * 0.8)).map { i -> Float in
            let t = Double(i) / sr
            let s = sin(2 * Double.pi * 440 * t) * exp(-t * 18)
            return Float(t < 0.3 ? s : s * 0.001)
        }
    }

    @Test func tailIsCutSoItStartsAtOnce() {
        let sr = 8000.0, c = close(sr)
        let r = SoundShape.reversed([c, c], sampleRate: sr)
        #expect(r.count == 2 && r[0].count == r[1].count)
        #expect(r[0].count < c.count / 2)          // the near-silent tail is gone
        #expect(r[0].count > Int(sr * 0.15))       // the decay itself is kept
    }

    @Test func swellsAndEndsWithoutAClick() {
        let sr = 8000.0
        let r = SoundShape.reversed([close(sr)], sampleRate: sr)[0]
        #expect(r.first == 0 && r.last == 0)
        let q = r.count / 4
        let early = r[0..<q].map(abs).max() ?? 0, late = r[(r.count - q)...].map(abs).max() ?? 0
        #expect(late > early * 4)                  // quiet first, the hit at the end
    }

    @Test func silenceIsLeftAlone() {
        let z = [Float](repeating: 0, count: 100)
        #expect(SoundShape.reversed([z], sampleRate: 8000) == [z])
    }
}

@Suite struct FaceTests {
    func run(_ f: Face, _ seconds: Double, speaking: Bool = false, working: Bool = false) {
        var t = 0.0
        while t < seconds { f.step(1.0 / 60, speaking: speaking, working: working); t += 1.0 / 60 }
    }

    @Test func fallsAsleepAfterTenQuietSeconds() {
        let f = Face()
        run(f, 9.5)
        #expect(f.mood == .awake)
        run(f, 1)
        #expect(f.mood == .sleeping)
        run(f, 3)
        #expect(f.step(1.0 / 60).open < 0.1)              // eyes shut
    }

    @Test func talkingWakesItAndItListens() {
        let f = Face()
        run(f, 12)
        run(f, 0.5, speaking: true)
        #expect(f.mood == .listening)
        #expect(f.step(1.0 / 60, speaking: true).open > 0.6)
    }

    @Test func thanksMakesItHappyThenItSettles() {
        let f = Face()
        run(f, 1)
        f.cheer()
        run(f, 0.4)
        #expect(f.mood == .happy)
        #expect(f.step(1.0 / 60).smile > 0.7)
        run(f, 2)
        #expect(f.mood == .awake)
        run(f, 1)
        #expect(f.step(1.0 / 60).smile < 0.05)
    }

    @Test func workingIsThinking() {
        let f = Face()
        run(f, 0.5, working: true)
        #expect(f.mood == .thinking)
        #expect(f.step(1.0 / 60, working: true).gazeY > 0.3)   // eyes up
    }

    @Test func criticallyDampedSpringNeverOvershoots() {
        var s = Spring(0, response: 0.3)
        s.target = 1
        var most = 0.0
        for _ in 0..<600 { s.step(1.0 / 60); most = max(most, s.value) }
        #expect(most <= 1.0001)
        #expect(s.settled)
    }

    @Test func shutEyesAreThinLinesAndOpenEyesAreOvals() {
        var p = FacePose()
        func height(_ e: [(Double, Double)]) -> Double { (e.map(\.1).max() ?? 0) - (e.map(\.1).min() ?? 0) }
        p.open = 1
        let open = height(FaceShape.eyes(p)[0])
        p.open = 0
        let shut = height(FaceShape.eyes(p)[0])
        #expect(open > 0.25 && shut < 0.15)
        #expect(FaceShape.glints(p).isEmpty)
    }

    @Test func aCalmFaceComesToRest() {
        let f = Face(calm: true)
        f.setAsleep(true)
        run(f, 6)
        #expect(f.settled)
    }
}

@Suite struct RedactTests {
    @Test func keysAreBlanked() {
        let groq = "gsk_" + String(repeating: "a1B2", count: 8)
        let nv = "nvapi-" + String(repeating: "Xy9_", count: 6)
        let ant = "sk-ant-api03-" + String(repeating: "Qw", count: 12)
        let text = "groq \(groq) nvidia \(nv) claude \(ant) Authorization: Bearer abcdefghijklmnopqrstuv \"api_key\": \"zzzzzzzzzzzzzzzz\""
        let out = Redact.secrets(text)
        #expect(!out.contains(groq) && !out.contains(nv) && !out.contains(ant))
        #expect(!out.contains("abcdefghijklmnopqrstuv") && !out.contains("zzzzzzzzzzzzzzzz"))
        #expect(out.contains("[key removed]") && out.contains("api_key"))
    }

    @Test func everydayTextIsLeftAlone() {
        let text = "open YouTube and search for lo-fi; clicked Send in 3.4 ms; model nvidia/nemotron-3.5"
        #expect(Redact.secrets(text) == text)
    }
}

@Suite struct VersionTests {
    @Test func comparesReleases() {
        #expect(Version.newer("v0.2.0", than: "0.1.0"))
        #expect(Version.newer("1.10.0", than: "1.9.9"))
        #expect(!Version.newer("0.1.0", than: "0.1.0"))
        #expect(!Version.newer("0.1", than: "0.1.0"))
        #expect(!Version.newer("v0.0.9", than: "0.1.0"))
    }
}

@Suite struct SkillTests {
    let figma = """
    ---
    name: Draw a rectangle in Figma
    when: draw a rectangle in figma, add a box in figma
    app: Figma
    ---
    Make sure a design file is open first.

    1. open Figma
    2. If you see "New design file": click New design file
    3. draw a rectangle {size}
    """

    @Test func readsAFile() throws {
        let s = try #require(Skill.parse(figma, file: "rect.md"))
        #expect(s.name == "Draw a rectangle in Figma")
        #expect(s.app == "Figma")
        #expect(s.steps.count == 3 && s.steps[0] == "open Figma")
        #expect(s.phrases.contains("add a box in figma"))
        #expect(s.notes.contains("design file"))
    }

    @Test func readsAPlainFileWithAHeading() throws {
        let s = try #require(Skill.parse("# Clear my desktop\nWhen: tidy my desktop, clean up the desktop\n- open Finder\n- tidy the desktop", file: "d.md"))
        #expect(s.name == "Clear my desktop" && s.steps == ["open Finder", "tidy the desktop"])
        #expect(Skill.parse("# Nothing to do here\nJust notes.", file: "n.md") == nil)
    }

    @Test func matchesWhatPeopleSay() throws {
        let s = try #require(Skill.parse(figma, file: "rect.md"))
        #expect(SkillBook.match([s], "hey swoop can you please draw a rectangle on Figma 300 by 200") == s)
        #expect(SkillBook.match([s], "make a rectangle in figma") == s)
        #expect(SkillBook.match([s], "draw a rectangle", frontApp: "Figma") == s)
        #expect(SkillBook.match([s], "draw a rectangle") == nil)
        #expect(SkillBook.match([s], "draw a circle in figma") == nil)
        #expect(SkillBook.match([s], "open youtube") == nil)
    }

    @Test func fillsTheSize() throws {
        let s = try #require(Skill.parse(figma, file: "rect.md"))
        #expect(SkillBook.steps(s, for: "draw a rectangle in figma 300 by 200").last == "draw a rectangle 300x200")
        #expect(SkillBook.steps(s, for: "draw a rectangle in figma").last == "draw a rectangle")
    }

    @Test func readsConditions() {
        let c = SkillBook.condition("If you see \"New design file\": click New design file")
        #expect(c?.needle == "New design file" && c?.step == "click New design file")
        #expect(SkillBook.condition("click New design file") == nil)
    }
}
