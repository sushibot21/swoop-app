import Foundation

/// How common apps work, so a request can say what to get done ("message Akanksha hello") rather than where to click.
/// A few lines per app go into the model's turn and the planner's, for the front app and any app the request names.
public enum Playbooks {
    static let entries: [(keys: [String], text: String)] = [
        (["teams"], """
        Microsoft Teams: to message someone, click the search box at the top (or cmd+e), type their name, then click the person in the results (or press return) to open your chat with them. The message box is "Type a message"; type there, and only send (return or the Send button) if the user asked to send. Chats are in the left list under Chat; a channel post is "Start a post". Calls: the Call button at the top of a chat.
        """),
        (["outlook"], """
        Microsoft Outlook: New mail (cmd+n) opens a draft with To, Cc, Subject and the body. In To, type the person's name once and pick the suggestion. Reply is cmd+r, reply all cmd+shift+r, forward cmd+j. Search is at the top (cmd+e or option+cmd+f). Send is the Send button (cmd+return), only when asked.
        """),
        (["slack"], """
        Slack: cmd+k jumps to a person or channel by name; the message box is at the bottom; return sends, so only press it when asked. Search is cmd+g.
        """),
        (["whatsapp"], """
        WhatsApp: the search box at the top of the chat list finds a person; click their chat; type in "Type a message"; return sends, only when asked.
        """),
        (["edge", "chrome", "safari", "arc", "firefox", "brave", "browser"], """
        Web browser: cmd+l focuses the address bar (type a site or search words, then return); cmd+t new tab; cmd+w close tab; cmd+[ back; cmd+r reload; cmd+f find on the page. To search inside a site (YouTube, Amazon) use the site's own search box, not the address bar.
        """),
        (["youtube"], """
        YouTube: the search box is at the top ("Search"); results list videos with their titles as links; click a title to play it. A channel's latest video: search the channel's name and take the first video under "Latest from <channel>" in the results (else the channel's Videos tab, newest first). k or space pauses and plays, f full screen, shift+n next video.
        """),
        (["spotify"], """
        Spotify: cmd+l or the Search box at the top finds songs, artists and playlists; double-click a song or click the green play button to play; space plays and pauses; cmd+right next track.
        """),
        (["finder"], """
        Finder: option+cmd+l opens Downloads, shift+cmd+o Documents, shift+cmd+d Desktop, shift+cmd+a Applications; cmd+f searches; select a file and press cmd+o (or double-click) to open it; cmd+delete moves to the Trash (only if asked).
        """),
        (["figma"], """
        Figma: tools by key: v move, r rectangle, o ellipse, l line, t text, f frame, p pen; drag on the canvas to draw; cmd+d duplicate; the layers list is on the left, properties on the right; cmd+/ searches menu commands. Home has New buttons: "New design file", "New FigJam file", "New Slides file".
        FigJam (a board, "– FigJam" in its title): the toolbar at the bottom is labelled: "Select tool", "Hand tool", "Marker", "Sticky note", "Shapes and connectors" (then "Square", "Ellipse", "Diamond", "Triangle", "Rounded rectangle", "Cylinder", "Connector", "Bent connector", "Curved connector"), "Text", "Section", "Table", "Stamp" (then "Thumbs up stamp", "Star stamp", "Heart stamp", "Question stamp", "Dot stamp"), "Comment", "Widgets, stickers, templates and more". Click a tool by its label, then click an empty part of the canvas to place it; type straight away to put words in a sticky, shape or text; Esc twice to finish. A connector: drag from one thing to another. Words on the board have #ids from 100000 (read off the screen): use them to find things. Keys: s sticky, shift+s section, t text, x connector, e stamp, c comment, m marker, v select, h hand.
        """),
        (["mail"], """
        Apple Mail: cmd+n new message (To, Subject, body); cmd+r reply; cmd+shift+d sends (only when asked); option+cmd+f searches mail.
        """),
        (["notes"], """
        Notes: cmd+n new note; the first line is the title; cmd+f finds; option+cmd+f searches all notes.
        """),
        (["calendar"], """
        Calendar: cmd+n new event, or double-click a time; cmd+t today; cmd+1/2/3/4 day, week, month, year.
        """),
        (["excel", "numbers", "sheets"], """
        Spreadsheets: click a cell or use the Name Box to go to one (like B4); type and press return to enter; tab moves right; cmd+f finds.
        """),
        (["word", "pages", "docs"], """
        Documents: cmd+f finds; cmd+b bold, cmd+i italic; cmd+s saves.
        """),
        (["powerpoint", "keynote", "slides"], """
        Presentations: cmd+shift+return or the Play button starts the slideshow; arrows move between slides; esc stops; cmd+n new slide (Keynote: shift+cmd+n).
        """),
        (["zoom", "webex", "meet"], """
        Video calls: mute is shift+cmd+a in Zoom (cmd+d in Google Meet); camera shift+cmd+v in Zoom (cmd+e in Meet); leave with the Leave button.
        """),
        (["system settings", "settings"], """
        System Settings: the search field at the top left finds any setting by name; panes are listed on the left.
        """),
    ]

    /// Know-how for the apps or sites in play, at most three.
    public static func notes(app: String, context: String, request: String) -> String? {
        // Whole words only ("word" is not in "password").
        let hay = " " + Norm.text(app + " " + context + " " + request) + " "
        var out: [String] = []
        for e in entries where e.keys.contains(where: { hay.contains(" " + $0 + " ") }) {
            out.append(e.text.trimmingCharacters(in: .whitespacesAndNewlines))
            if out.count == 3 { break }
        }
        return out.isEmpty ? nil : out.joined(separator: "\n")
    }
}
