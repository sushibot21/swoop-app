import AppKit

// Swoop: talk, it clicks. A single native process: hotkey, speech, Accessibility grounding,
// input events and the model client all live here, with no local server hop in between.
// MCP relay for other agents: stdio in and out, no UI. See MCP.swift.
if CommandLine.arguments.contains("--mcp") { MCPRelay.run() }

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
