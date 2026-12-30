import AppKit
import SwoopCore

extension Agent {
    /// A skill asked for by name: its steps, filled in for this request, done one at a time with the usual checks.
    func runSkill(_ skill: Skill, _ text: String, _ st: RunState) async -> String {
        let steps = SkillBook.steps(skill, for: text)
        DebugLog.note("skill", "\(skill.name): " + steps.joined(separator: " \u{2192} "))
        st.steps.append(["cmd": "Skill: \(skill.name)", "ms": 0, "via": URL(fileURLWithPath: skill.file).lastPathComponent])
        overlay.message("Using your skill", detail: skill.name, style: .info, hold: 2)
        return await runChecklist(text, steps: steps, st)
    }

    /// Whether the front window shows these words now (for a skill's "If you see …" steps).
    func screenShows(_ words: String, pid: pid_t) -> Bool {
        let w = Norm.text(words)
        guard !w.isEmpty else { return false }
        if Norm.text(AX.context(pid: pid)).contains(w) { return true }
        guard let snap = AX.snapshot(pid: pid) else { return false }
        return snap.elements.contains { Norm.text($0.label + " " + $0.value).contains(w) }
    }
}

extension HandsFree {
    /// Said one of your skills' phrases: that is a request even when it does not sound like one.
    static func asksForSkill(_ text: String) -> Bool {
        SkillLibrary.shared.match(text, front: NSWorkspace.shared.frontmostApplication?.localizedName) != nil
    }
}
