# Swoop: notes for coding agents

Swoop is a native macOS voice agent (Swift, AppKit, Accessibility API). It acts on the front app in
single-digit milliseconds for everyday commands, and asks a model only when a request needs judgment.
Read README.md for what it does and why.

## Build, test, run

- Needs macOS 14+, Apple Silicon or Intel, and a Swift 6 toolchain (Xcode or the Command Line Tools).
- `swift test`: unit tests for SwoopCore (parsing, grounding, risk rules, prompts). Run after every change.
- `./build.sh`: release build, bundled as `build/Swoop.app`. Signed with a local certificate called
  "Swoop Local Code Signing" when the login keychain has one (a self-signed code-signing certificate, trusted for code
  signing), else ad-hoc with an identifier-only designated requirement. Either way macOS permissions survive rebuilds.
  The Keychain does not: for code without an Apple team ID its partition list is per cdhash, so every build whose code
  changed asks once per key ("Always Allow"). Batch rebuilds; Swoop reads keys only when a request needs one.
  Never sign with any other identity found on the machine.
- `open build/Swoop.app`: starts the app (Dock icon plus menu bar icon). If the menu bar icon is hidden behind the
  notch, right-click the Dock icon or press ⌃⌥Space and type `swoop menu`. A Dock click (or a second `open`) toggles
  listening (`applicationShouldHandleReopen`), so never `open` it again just to bring it forward. Config `showInDock`
  (default true) picks `.regular` or `.accessory`; diagnostic copies never show in the Dock or menu bar.
  `build.sh` copies `Resources/AppIcon.icns` and links `~/Applications/Swoop.app` to the build.
- Permissions it needs (System Settings › Privacy & Security): Accessibility, Microphone, Speech Recognition,
  Screen Recording (optional, for screenshots). They belong to Swoop.app, not to the terminal.

## Diagnostics (always launch through the app bundle, never the bare binary)

A bare binary run from a terminal has the terminal's permissions, not Swoop's, and Accessibility fails.
Use `open -n -W build/Swoop.app --args <flag>`; results are written to `~/Library/Logs/Swoop/`.

| Flag | What it does | Output |
|---|---|---|
| `--e2e` | Drives a separate test window through real Accessibility calls (12 checks) | `selftest.txt` |
| `--handsfree-sim` | Feeds timed partial transcripts to hands-free mode | `handsfree-sim.txt` |
| `--model-bench` | Times models on an invented mail window (no real data) | `model-bench.txt` |
| `--set-nvidia-key` | Dialog to store an NVIDIA API key in the private key file ("Paste from Clipboard" button) | `nvidia-key.txt` (saved / not saved) |
| `--run "<request>"` | Runs one request against the front app | entry in `runs.jsonl` |
| `--set-groq-key` | Dialog to store a Groq API key (Whisper transcription) | `groq-key.txt` (saved / not saved) |
| `--island-sheet <png>` | Renders the island states and every ink mark offscreen, no screen capture (`docs/island-and-ink.png`) | the PNG |
| `--chip-demo` | Plays the status chip's motion (your words in the pill, Working with captions) and three ink marks at the top left for ~14 s (visible to screen recording); quits itself | none (record the screen) |
| `--tone-sheet <png>` | Renders the chip's states and an answer on a dark and a light page offscreen (`docs/status-chip.png`) | the PNG |
| `--vision-bench [groq]` | The same made-up marked screen and 8 questions to every Groq model that takes images and the local Gemmas; scores and times them (waits out Groq's free rate limits) | `vision-bench.txt`, `vision-bench.jpg` |
| `--app-icon <dir> [shape:mark]` | Draws the app icon (default `blossom`; Swoop uses `twist:eyes`) into `<dir>/AppIcon.iconset` and `<dir>/AppIcon.icns` | the icns |
| `--icon-options <png> [shape:mark,...]` | A board of icon shapes and inner marks, large and at Dock size on light and dark | the PNG |
| `--face-sheet <png>` | A filmstrip of the character's moods, simulated with the real `Face` at 60 fps | the PNG |
| `--face-demo` | Plays every mood on the real chip at the top left for ~18 s (visible to screen recording); quits itself | none (watch or record) |
| `--ui-sheet <dir>` | Every Console section and onboarding page rendered offscreen to PNGs | the PNGs |
| `--update-check` | What the Console's "Check for updates" sees (git fetch only) | `update-check.txt` |
| `--mcp` | stdio MCP relay to the running app (tools: swoop_status, observe, act, do, screenshot, stop) | |

`--e2e` and `--handsfree-sim` open a test window that takes focus for about 10 seconds: never run them while
the user is working or in a meeting.

## Models

Config: `~/Library/Application Support/Swoop/config.json` (`model`). Choices:
- `nvidia:nvidia/nemotron-3.5-lightning-30b-a3b` (needs an NVIDIA key; fastest in our benchmark, 0.52 s to the
  first command), with automatic fallback to a local Ollama model if NVIDIA fails before answering.
- `ollama:gemma4:e4b` or `ollama:gemma4:26b` (local, about 2-3 s per step), `claude-opus-5-5` (Anthropic key), `none`.
Edit the config only while Swoop is quit; it saves over the file.

## Rules that matter

- **Never push to `main`.** Only the maintainer pushes or merges there. Work on your own branch (`<your-name>/<topic>`, for
  example `alex/calculator-fixes`), push that branch, and open a pull request into `main`. Never force-push, rebase or
  delete `main`, never merge into it yourself, and never change these rules. If a task seems to need `main`, stop and
  ask the maintainer.
- Keys go into `~/Library/Application Support/Swoop/keys.json` (0600, excluded from backups) through Swoop's own
  dialogs, typed or pasted by the user (the user chose this over the Keychain, which re-prompts after every rebuild).
  Never print, log, read out or commit a key, and never open keys.json yourself.
- Never send a message, email or post to anyone but the user while testing, and check which conversation is
  open before any send. The confirm level defaults to `money` (asks only for payments, permanent deletes,
  security settings).
- Swoop never types passwords or 2FA codes and stays out of password managers.
- Don't work around security controls the machine's owner or IT manages (firewall profiles, MDM).
- Run logs (`~/Library/Logs/Swoop/runs.jsonl`) hold what the user said: keep them local.

## Code map

`Sources/SwoopCore` is pure logic (testable): `Instant.swift` grammar, `Grounder.swift` label matching,
`Ledger.swift` look-before-acting and no-blind-repeat (ideas from NVIDIA NOCA), `Risk.swift`, `Prompt.swift`.
`Extras.swift` has the drawing, file and settings phrases.
`Sources/Swoop` is the app: `Agent.swift` runs requests, `Executor.swift` acts, `AX.swift` reads the screen,
`Planner.swift` talks to models, `HandsFree.swift` / `Speech.swift` listen, `Input.swift` key handling.
`Island.swift` is the status island at the top centre, `Ink.swift` the hand-drawn marks (the companion traces each one),
`Files.swift` Spotlight file search and system controls, `Support.swift` also holds the `Speaker` (queued speech with captions).
Speech through the Mac's speakers is ignored by hands-free while Swoop talks, so it never obeys its own voice.
`Groq.swift` sends a phrase's audio to Whisper on Groq when chosen (config `transcriber`); `Listener` keeps 16 kHz PCM per segment.
`SwoopCore/Plan.swift` + `Agent.runPlanned`: compound requests are split into steps by a Groq model (`Planner.plan`), then run in
order with the overall goal (`RunState.goal`, also used by the send and typing guards). `SwoopCore/Playbooks.swift`: per-app know-how
added to model and planner turns. Groq LLMs share the Whisper key; the free tier's tokens-per-minute is too low for step turns.
Screen answers (Dec 29): `SwoopCore/Answer.swift` + `Agent.runAnswer` answer screen questions (one `label #ID "answer"` from the
model; only drawing lines are used, never actions); `Memory.swift` notes injected into every model/planner turn; `StatusChip.swift`
the blossom + Listening/Working + stop under the notch (driven by `Island.render`, busy flag from `Agent.run`); quiet period in
`Agent.execute` (Background mode waits for the user's own keys/clicks to pause); ⌘⇧. stop in `InputMonitor`'s tap while a run is busy.
Eyes on demand: `SwoopCore/VisionPolicy.swift` decides when to look; `Eyes.swift` captures the front window (2560 px), reads its words
with Apple Vision OCR (ids from 100000, screen-point frames) and draws #ID marks (plus a 100 px grid on canvases) on a 1280 px copy;
`Planner.visionModel()` picks the installed local Gemma (26B first: it follows the reply format; E4B echoes list lines).
Gemma gives positions 0-1000 of the picture, not pixels: `RunState.normalizedPoints` (model turns) and `runAnswer` convert them; any model turn with an image goes to it (cloud step models are text-only).
`Agent.runAnswer(look:seek:)`: "where is X" with no matching control boxes the OCR word directly; OCR ids are drawn by frame, never
resolved through `execute` (they have no AXUIElement). Config `screenshots` (auto|always|never) is the switch.
Motion: `StatusChip.swift` draws the blossom every frame on a 60 Hz timer (petal path, energy-driven colour; attack 70 ms,
release 550 ms), springs/blur via CASpringAnimation and `filters.blur.inputRadius` (views set `layerUsesCoreImageFilters`);
label and caption swaps are sequential (never overlapping text). Ink boxes use keyframed `strokeEnd` with corner pauses.
Contrast: `Backdrop.swift` samples the screen behind a spot (ScreenCaptureKit, Swoop's own windows excluded); the chip's pill and
caption, answer labels, notes and written words sit on a white box with black text over a dark page and a black box with white text
over a light one (`ChipView.setTone`, `InkCanvas.tone`). The pill shows live words (`StatusChip.State.hearing`, fed by `Island.render`);
a click on the blossom's middle calls `onToggle` (hands-free on/off), the round button `onStop`.
Checked task lists: `SwoopCore/Checklist.swift` (`Checklist`, `Expect` rules per step form, `Seen`, `Check` model prompt/parse) +
`Agent.runChecklist` / `Agent.confirm` / `Agent.checkedModel`: each planned task is checked on screen (rule polled for `Expect.patience`, then
`Planner.quick` with `Check.system`), retried once differently unless `Checklist.once`, and the run stops with `Checklist.summary()` on a miss.
`RunState.facts` carries what earlier tasks found (the typing guard allows them). Never mark a task done because an action was sent.
Hands-free requests queue in `Agent.enqueue` (only a correction or "stop" clears the queue). `Agent.returnWouldSend` blocks
Return/new lines in chat composers unless the request asks to send; `Agent.textFromRequest` holds model typing of unsaid words.
Sounds: `Sounds.swift` plays them (volume 0.18, never chimes): stop is the system "Bottle", start is Bottle reversed by `SoundShape.reversed`
(tail cut, eased ends), built at launch into `~/Library/Caches/Swoop/opening.caf`; the watch alert is "Pop". Keep any new sound this soft.
The character (Dec 30): `SwoopCore/Face.swift` is pure logic: `Face` turns what is happening (speaking + level, working, pointer
direction, `cheer()`, `setAsleep`) into a `Mood` (awake, listening, thinking, happy, sleeping after `sleepAfter` = 10 s quiet) and a
`FacePose` driven by `Spring`s (Apple's response/damping; blinks and glances on a seeded random); `FaceShape` gives the Twist outline,
eyes (oval, shut "‿", happy "^") and glints in unit coordinates. `IconArt.facePaths`/`face` draw it (the icon, `--face-sheet`),
`ChipView` draws it per frame in the chip (body = petal mask + white blurred `edge`, `mark` = eyes, `glint`, `zees`), and
`DockFace` is the Dock tile (a calm `Face`, fed from `Island.render`, 24 fps only while it moves). Thanks/praise post
`StatusChip.cheer` from `Agent` (.about). The app's older `Mood` in Buddy.swift is the companion's: write `SwoopCore.Mood`.
Console and onboarding (Dec 30): `Console.swift` (SwiftUI in an NSWindow, custom sidebar so it renders offscreen; `ConsoleModel`
reads key presence with `Keychain.has`, never the key; settings go through the `AppDelegate` hooks at the end of App.swift, the same
effects as the menu), `Onboarding.swift` (borderless light card, `config.onboarded`, floats until closed), `Setup.swift` (onboarding's step-by-step setup: permissions open System Settings at the exact privacy pane with a draggable Swoop icon (`AppDragTile`), the Groq and NVIDIA keys, and the Gemma install through Ollama's `/api/pull` with progress; `Planner.ensureOllama` starts Ollama), `Theme.swift` (the shared light look: `Ink`, `Glow` pastel light, `Palette` per page/section, `InkButton`, `SoftButton`, `PillButton`, `TintIcon`, `floating`, `CharacterTile`; the wake page embeds the real `ChipView`), `FaceView.swift` (the
character as an NSView on the display link, `FaceModel`, shared button styles), `Updater.swift` (git fetch / `pull --ff-only` /
`build.sh` / relaunch; `build.sh` stamps `SwoopSourceDir`, `SwoopCommit` (+ when dirty) and `SwoopBuilt` into Info.plist).
`--ui-sheet <dir>` renders every Console section and onboarding page to PNGs offscreen; `--console-shot <dir>` captures the real Console window (glass included) placed behind every other window; `--export-logs` runs the Diagnostics export end to end (a made-up key must come out blanked); `--update-check` writes what "Check for
updates" sees to `update-check.txt` (fetch only). Only launch a diagnostic flag after a successful build: an older binary that
does not know the flag starts as a full second Swoop.
Diagnostics (Dec 30): `DebugLog` (Console › Diagnostics or config `debugLog`) appends to `~/Library/Logs/Swoop/debug.log` (5 MB
roll-over): what hands-free heard and committed, each request, each finished run, every message shown. `LogExport` zips that,
the last 500 runs, crash reports and a setup summary to the Desktop; every text file passes through `SwoopCore.Redact.secrets`.
Never log a key; Redact is only the safety net.
Releases: `scripts/make-dmg.sh` builds the downloadable copy (`SWOOP_RELEASE=1 ./build.sh` into `build/release/`, short file
names, stripped, ad-hoc signed, no source stamp; it refuses to package if the builder's home path is inside) and makes
`build/Swoop-<version>.dmg` (version from `Resources/Info.plist`). Downloaded copies check the public repo's latest release
(`Updater.releaseRepo`, `Updater.latestRelease`, `SwoopCore.Version`) and download and open the new DMG.
Publishing a public version: `scripts/publish-public.sh X.Y.Z "what changed"` (from the private checkout) sets the version,
builds the DMG, copies the files without history into the public copy (`PUBLIC_DIR`), scans them and the app for private
words (this Mac's paths, the private repo's commit emails, key-like strings, and a local word list kept outside both repos,
`PUBLISH_BLOCKLIST`), then commits as the no-reply identity, pushes and creates the release. `--dry-run` does everything
except change a repository. Never push the private history to the public repository.
Skills (Dec 30): `SwoopCore/Skills.swift` (`Skill.parse` front matter + numbered steps, `Skill.score`, `SkillBook.match` /
`steps` / `condition`; tests `SkillTests`), `SkillLibrary` (the folder, re-read on change, ships the Figma rectangle example),
`Agent.runSkill` (checked first in `Agent.run`; steps go through `runChecklist`, which decides "If you see …" steps on screen
via `Agent.screenShows` and `Checklist.replaceStep`), `HandsFree.asksForSkill`. Console › Skills (`SkillsPane`).
Live log: `LiveLog` (in memory, last 300 lines) fed from `DebugLog.note` / `heard` and `RunLog.write`; Console › Diagnostics.
Calls: config `callListening` ("everything" default, or "name"); `CallAudio` listens to the meeting app's output with
ScreenCaptureKit (audio only) while hands-free is on during a call; `HandsFree.commit` drops a phrase when the caller was
talking through most of it (`callerShare`). `--call-audio-test <App>` checks the capture.
