import Foundation

/// When Swoop should look at the screen (a screenshot to a vision model) instead of reading Accessibility text alone.
/// Looking costs seconds, so it is on demand: canvas apps, requests about how things look, and windows with little to read.
public enum VisionPolicy {
    /// Apps whose content is drawn, not listed: shapes on a canvas have no Accessibility entries.
    static let canvasApps = ["figma", "figjam", "sketch", "miro", "canva", "photoshop", "illustrator", "affinity", "pixelmator",
                             "blender", "rive", "after effects", "premiere", "final cut", "procreate", "freeform", "whimsical",
                             "excalidraw", "tldraw", "preview", "photos", "keynote", "framer", "spline", "penpot", "lucid"]

    /// A canvas app, or a browser tab showing one (the window title names it).
    public static func isCanvas(app: String, title: String) -> Bool {
        let a = app.lowercased(), t = title.lowercased()
        return canvasApps.contains { a.contains($0) } || canvasApps.contains { t.contains(" \($0)") || t.hasSuffix($0) || t.contains("\($0) ") }
    }

    static let visualWords: Set<String> = [
        "looks", "picture", "pictures", "image", "images", "photo", "photos", "thumbnail", "thumbnails",
        "icon", "icons", "logo", "logos", "chart", "charts", "graph", "graphs", "diagram", "design", "layout", "colour", "color",
        "colours", "colors", "coloured", "colored", "shape", "shapes", "rectangle", "canvas",
        "showing", "shows", "wearing", "holding", "drawn", "illustration", "font", "background",
        "red", "orange", "yellow", "green", "blue", "purple", "pink", "black", "white", "grey", "gray", "brown", "dark", "bright",
        "dog", "cat", "man", "woman", "person", "people", "face", "car", "map", "artboard",
    ]

    /// Whether this request should get a screenshot. `labeled` is how many named controls the window has.
    public static func wanted(request: String, app: String, title: String, labeled: Int) -> Bool {
        if labeled < 6 { return true }
        if isCanvas(app: app, title: title) { return true }
        let words = Norm.text(request).split(separator: " ").map(String.init)
        return words.contains(where: visualWords.contains)
    }

    /// The request is about how things look (colours, pictures, shapes): the words on screen will not answer it.
    public static func needsPicture(_ request: String) -> Bool {
        Norm.text(request).split(separator: " ").map(String.init).contains(where: visualWords.contains)
    }

    /// "Huawei chip" -> "Huawei": the kind of thing named is not part of its text on screen.
    public static func seekWords(_ q: String) -> String {
        let kinds: Set<String> = ["chip", "chips", "button", "tab", "link", "icon", "tag", "label", "text", "field", "box", "card", "pill",
                                  "option", "menu", "item", "word", "words", "the", "a", "an"]
        let kept = Norm.text(q).split(separator: " ").map(String.init).filter { !kinds.contains($0) }
        return kept.isEmpty ? q : kept.joined(separator: " ")
    }

    /// The model said it could not see the answer in the text: worth one look.
    public static func saysCannotSee(_ line: String) -> Bool {
        let l = line.lowercased()
        return ["can't see", "cannot see", "can not see", "not on screen", "not visible", "don't see", "do not see", "no text"].contains { l.contains($0) }
    }
}
