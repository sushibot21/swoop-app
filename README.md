# Swoop

Talk, it clicks. A native macOS voice-and-screen agent in the spirit of OpenAI Skydive and the open-source Freefall, rebuilt from scratch around one goal: **single-digit milliseconds from knowing what you said to acting on it**.

**Double-tap right ⌥ or right ⌘** and just talk: Swoop listens hands-free and acts while you are still speaking. Say "search for Mira then click add contact", "type see you at 5 and send it", "turn the volume down", "where is the export button". Double-tap ⌥ again (or say "stop listening") to stop; say "stop" to cancel what is running. You can also turn on **hold right ⌥ to talk** in the menu (off by default, since holding Option is common in design apps), or press **⌃⌥Space** and type. **Esc twice** stops what Swoop is doing (and does nothing when it is idle, so Esc in Figma or a dialog is left alone).

![The status chip under the notch (Listening, your words as you say them, Working with the step under way) and an answer, on a dark page and a light page](docs/status-chip.png)

## Install

1. Download the Swoop `.dmg` from [the latest release](https://github.com/sushibot21/swoop-app/releases/latest).
2. Open it and drag Swoop into Applications.
3. Open Swoop. The first time, macOS says it can't check the app (it isn't notarized yet): open **System Settings › Privacy & Security**, scroll down, click **Open Anyway** next to Swoop, and confirm. You only do this once.
4. Swoop's welcome sets it up one step at a time: permissions, optional Groq and NVIDIA keys, and the Gemma vision model.

Needs macOS 14 or later on a Mac with Apple silicon. Updates: right-click Swoop in the Dock › Open Console › Updates. Something not working? Console › Diagnostics › Export logs, and attach the zip to an issue.

## How it is fast

Freefall runs a Swift app that streams frames and audio to a Python "brain" over a local WebSocket, and sends anything that names a target ("click Send") to a model. Skydive streams your whole desktop as video to GPT-6.1 Terra. Swoop does three things differently:

1. **One process.** Hotkey, speech, Accessibility, input events, overlay and model client are in one Swift binary. No server hop.
2. **Targets are found locally.** The front window's Accessibility tree is read in one pass (batched attribute reads) while you are still talking. "Click Send" is matched against it in microseconds, then pressed with one Accessibility call. Most everyday requests never touch the network.
3. **The model only when judgment is needed**, and then streamed: every command line runs the moment its newline arrives, while the model keeps writing.

```mermaid
flowchart LR
    K[Hold right ⌥ / ⌃⌥Space] --> P[Read ahead: front window's AX tree<br/>+ warm TLS to the API]
    K --> S[On-device speech<br/>partials, early final]
    S --> G{Instant grammar<br/>~10-30 µs}
    G -->|parsed| R[Find target in AX tree<br/>~0.1-0.3 ms on 2,000 controls]
    G -->|needs judgment| M[Claude, streaming<br/>one command per line]
    M -->|each line as written| R
    R --> X[Safety gate<br/>send, delete, pay, quit ask first<br/>passwords and codes handed back]
    X --> E[Execute: AX press / focus / insert<br/>or input events in Drive]
    E --> O[Companion<br/>flies to target, shows ms]
```

## Measured latency

### In a real app

`Swoop --e2e` launches a separate test app and drives it through real Accessibility calls, with the window read ahead as it is while you talk. The test app stamps every state change on the system's monotonic clock, so "app reacted" is measured across processes.

| Request | Swoop dispatched | App reacted |
|---|---|---|
| select Ines Duarte (table row) | 0.9-1.5 ms | 1.4-2.1 ms |
| click Add contact (button) | 3.6-4.4 ms | 2.8-3.6 ms |
| search for Theo (focus, type, return) | first change in 5.6-11 ms | 5.6-11 ms |
| type Lunch at 1 into the notes field | 25 ms | 25 ms (see below) |
| dry run, where is, Guide mode | 0.03-0.1 ms | no change, by design |

**Median: request understood to app reacted, 5.6 ms. Worst: 25 ms.** The worst case is the target app activating a text field it was not editing (AppKit builds the field editor and focus ring before it accepts text). Swoop's own share of that step is about 1.3 ms. Inserting into a field behind the app's back would be faster but can skip the app's own change handlers, so Swoop does not.

Two fixes the self-test drove: AppKit buttons block an Accessibility press until their highlight flash ends (about 100 ms), so presses are now dispatched and confirmed within 3 ms instead of awaited; and field checks are one batched read instead of seven round trips.

### The decision path

Parse + find target, synthetic window with 2,007 controls, 500 runs per phrase (`Swoop --bench`):

| Phrase | p50 | p99 |
|---|---|---|
| new tab / press command shift t / scroll down | 11-27 µs | 20-100 µs |
| open safari | 23 µs | 35-53 µs |
| search for Mira | 32 µs | 48-113 µs |
| click the send button | 0.18 ms | 0.27-0.50 ms |
| select Theo Brandt | 0.24 ms | 0.33-0.67 ms |
| **All phrases** | **0.08-0.17 ms** | **0.25-0.46 ms** |

The rest of the path:

| Stage | Budget |
|---|---|
| Reading the window ahead (during speech) | 11-60 ms, off the critical path |
| Speech final after release | 0 ms if speech settled 160 ms before release, else up to 350 ms |
| Model path (only when needed) | first action roughly 0.3-1.5 s, depending on model |

Every request logs its marks and per-call Accessibility timings to `~/Library/Logs/Swoop/runs.jsonl`. Menu: **Last run timings**.

## Hands-free: acting before you finish speaking

Recognition runs on the Mac in short segments that renew after every command. Each partial transcript is split into clauses:

- A clause you have moved past ("search for Theo **then** click …") is final and runs at once, while you keep talking.
- A short self-contained command ("new tab", "scroll down", "click Add contact" when exactly one control has that name) runs after it has been steady for 0.26 s.
- Free text ("type …", "search for …") runs after a 0.6 s pause, since nothing else can tell where it ends.

Commands from one breath run in order; a new request replaces a model task still running. Anything that is not a Swoop command goes to the model with an instruction to do nothing if it was conversation, not a request. Each command is pinned to the tab or chat that was showing when you said it.

Turning listening on and off makes one soft sound each, at a low volume, never a chime: off is the Mac's "Bottle", and on is that same sound played backwards (built at launch from the system file: its quiet tail is cut so it starts at once, both ends eased so neither clicks; `SoundShape.reversed`, `Sounds.swift`). Menu › Sounds turns them off.

Simulated with real partial-transcript timing against the test app: "search for Theo" ran 16 ms after "then click" was heard, "click add contact" 0.28 s after it was said.

## Say what you want, not where to click

A sentence with several requests that build on each other ("open YouTube on Edge, search for the latest PewDiePie video and play it") is planned once: a model on Groq (GPT-OSS 120B, about half a second) writes the steps in order (open Edge, search YouTube, click the first video) and Swoop does them one at a time, each through the instant grammar when it can and the step model otherwise. Text it types and any send still have to come from your own words.

**A channel's latest video, the way Skydive finds it.** For "their latest video" Swoop searches the channel's name with YouTube's own search box and plays the first video under "Latest from <channel>" in the results (the shelf is found by its section of the page, not by guessing a position; Shorts don't count). Only when the results have no such shelf does it open the channel and its Videos tab, newest first, and only after that does it sort the search by upload date. Said from another app (Teams, Figma), YouTube comes up in your browser first and the same search follows. Tested against each channel's own Videos page: Dude Perfect and MKBHD both played their newest upload (4-8 s, Skydive about 20 s).

**A task counts only when the screen shows it.** The steps are written down as a numbered task list first (shown under the blossom: "2/4 search for Dude Perfect"), in the order you said them. After each task Swoop waits for the screen the way a person would, then checks it: the app is in front, the page is that site, the search words are in the address or title, a video page is open, the field shows the words. The address can change before the page does (YouTube), so a search counts only once the results themselves show the words, and a video only once its page shows what was searched for (the channel's name). When no rule fits, or the rule says no, a fast text model (Groq GPT-OSS 120B, about a second) reads the screen and answers yes or no with evidence, and notes any value the task found (a result, a number) so a later "type the result from step 2" can use it. A miss gets one more try, done a different way, with the whole list in front of the model (what is done, with its evidence, what is next, what was found). Sending, deleting, paying and anything that makes or types something is never retried. A second miss stops the run and says which task didn't happen and why ("Did 2 of 4. Task 3 (click the first video) didn't happen: no video opened"); "Done" means every task was seen done. Single requests the model works out are checked the same way. On canvases (Figma and the like) the text check can't see shapes, so Swoop says "Done, but I couldn't check it" instead of guessing. The last eight requests, with their task lists and what they found, are kept for follow-ups.

Swoop also knows how the common apps work (Teams, Outlook, Slack, WhatsApp, browsers and YouTube, Spotify, Finder, Figma, Mail, Notes, Calendar, Office, Zoom, System Settings): a few lines of know-how go to the model for the apps in play, so "message Akanksha hello on Teams" needs no "click here, click there".

While a video, music or a call plays through the Mac's speakers, the microphone hears it too, so hands-free then runs only Swoop's own commands (pause, volume, open, search). Start with "Swoop, …" to have anything else done. With headphones this never applies.

## A list, one by one

Everything you say in hands-free goes on a list and runs in the order you said it, one at a time: "open Teams, select Akanksha and type hello" does all three, and a request you add while one is running waits its turn instead of replacing it. The island shows what is up next. Only a correction ("no, open Slack", "actually …", "I meant …", "scratch that") or "stop" clears what is waiting.

## Better hearing with Groq (optional)

Speech recognition can use Whisper on Groq (whisper-large-v3-turbo, free key from console.groq.com) instead of the Mac's own recognizer. It is clearly better with accents, names and mixed English and Hindi, and takes a few hundred milliseconds per phrase. The trade-offs: it hears whole phrases, so with Groq requests run at each pause rather than while you are still talking, and the audio of each phrase you say to Swoop goes to api.groq.com. The Mac's own words are kept as the fallback if Groq is slow or fails, and silence is never sent. Menu › Speech recognition › Set Groq API key…, then pick Groq Whisper (or `open -n build/Swoop.app --args --set-groq-key`).

## Changing its mind

Acting before you finish means sometimes acting too soon. If Swoop ran "open Spotify" early and the sentence carries on ("…on the left in Edge, and YouTube on the right"), it takes the early step back at the pause (hides Spotify and returns to where you were; closes a tab it opened; moves windows back; reverses a scroll or volume change) and then does the whole request. Steps already followed by "then" are final and never repeated.

## Windows and sites

- "Two Edge windows side by side", "open Edge in two windows", "side by side": a second window if needed, then left and right halves, set directly through Accessibility.
- "Spotify on the left and YouTube on the right", with a browser in front or named anywhere in the sentence: two browser windows side by side, a site loaded in each. With two apps named, the apps split the screen instead.
- "Put Spotify on the left", "snap right", "maximize".
- When several controls share a name, Swoop puts numbers on them and asks which; "the second Designing with AI" picks directly.

## Never in the wrong window

Swoop records what the target app is showing (window, page URL, conversation) when a request starts. Before every action it checks again: if you clicked or typed and the tab, chat or window changed, it stops and says so. Before any send, it checks the conversation is the one the message was typed in. Agents over MCP get the same check against their last `swoop_observe`, and a remembered control that moved or disappeared is never acted on.

## Look before acting, never repeat blindly

Two habits borrowed from NVIDIA's open-source computer agent NOCA (NVIDIA-Labs Open Computer Agent), rebuilt natively so they cost about a millisecond instead of NOCA's sandbox and HTTPS hops:

- **Act only on the screen the plan was made from.** When the model is shown the window, Swoop takes a stamp of it (front window, its frame, where focus is). Just before each step it takes another. If the app moved on by itself in the meantime (a draft opened, a dialog came up, focus jumped), the step is held, the window is read again and the model re-plans. A control read earlier must still be where it was and enabled. In Drive mode the real pointer never clicks through a window covering the control.
- **Reconcile, never replay.** Steps that would duplicate something (typing, Send, New, Add, Create, new tabs and windows) are written down before they run, with the stamp. If a later model turn asks for the same step, the evidence decides: typed text already in the field, or a window that changed after the step, means it worked and is skipped. A step that visibly did nothing gets one more try, then never again. Steps that were cut short count as uncertain and go through the same check.

The self-test covers both with a scripted model: asking twice for "Add contact" adds one contact, typing the same note twice leaves one copy, and focus jumping before the first step makes Swoop look again.

## Modes

| Mode | What happens |
|---|---|
| Dry-run | The companion shows exactly where it would act. Nothing is touched. |
| Background (default) | Acts inside the app through Accessibility. Your pointer stays yours. (Skydive has no equivalent; it takes over the mouse.) |
| Drive | Real mouse and keyboard. Touching the mouse or keyboard makes it yield. |
| Guide | Points at controls in order with short labels and explains. You do the clicking. |

## The companion

![The companion's expressions](docs/buddy-expressions.png)

A small pick-shaped pointer with a quiet face. It flies to each target with a little stretch, squishes when it presses, and changes expression with what it is doing: idle, listening (one ring that follows your voice), thinking (three dots), working, happy, curious (dry run), worried (amber, waiting for a confirmation), sad (grey, could not find it), sleepy (stopped). It blinks now and then. Everything Swoop shows (the companion, the island, the status chip and its marks) appears in screen recordings and screen shares, so a recording or a shared screen shows what it did; Menu › "Show Swoop in screen recordings and shares" hides it all again.

`Swoop --buddy-sheet out.png` renders every expression offscreen.

## The island, drawing and talking

![The island in each state, and every kind of mark](docs/island-and-ink.png)

**The island.** A small black shape at the top centre of the screen. On a Mac with a notch it grows out of the notch; elsewhere it sits inside the menu bar. It shows Swoop's mark, a live mic meter while listening, and one line under it: what Swoop hears as you speak, "Thinking…", the step it is doing, and what it says, word by word. Click it to start or stop listening; right-click it for the Swoop menu (handy when the menu bar icon is hidden behind the notch). Menu › "Status at the top of the screen" turns it off and brings back the bubble by the pointer.

**Drawing on the screen.** Swoop can mark your screen by hand, the way a person at your shoulder would: a loop around a control, an underline, a curved arrow with a short handwritten label, a box, a marker swipe, handwritten words, or a small card with one sentence. The companion cursor goes to where the pen starts and traces each mark as it is drawn. Nothing is clicked. Say "where is the export button" (a snug purple box), "circle the send button", "underline total in red", "draw an arrow to the search field", "write nice work on the screen", and "erase that" (or Esc twice) to wipe it. Lines are Swoop's light purple unless you name a colour; written words and notes sit on a white or black rounded box, whichever stands out from the page. Every shape is exact (rounded boxes, true ellipses, straight underlines, smooth arrows, clean lettering): only the drawing-on has a pen's motion. Marks also fade when you click or scroll, when Swoop next acts on the screen or shows something new, or after 3 minutes.

**Answers on the screen.** Ask about what you are looking at ("how many subscribers does this channel have?", "what's the total on this invoice?", "how do I export this?") and Swoop boxes the place the answer comes from and puts the answer under it in a large label, the way Skydive does: a black label with white text on a light page, a white one with black text on a dark page. Nothing is clicked. The window's text (from Accessibility, never a picture) goes to Groq GPT-OSS 120B, else the NVIDIA step model; about 1.2 s end to end.

**Seeing the screen, on demand.** Swoop reads Accessibility text first (milliseconds). It looks at the screen only when the task needs it: a canvas app (Figma, Miro, Canva, Photoshop and the like, also in a browser tab), a request about how things look (colours, pictures, thumbnails, shapes, layout), a window with little to read, or when the text model says it can't see the answer. A look is one capture of the front window:
- its words are read on this Mac (Apple Vision text recognition), so "where is the Huawei chip" on a Figma canvas is boxed straight from the recognised word, no model, about 1.5 s;
- text questions on a canvas ("what's the price of the first laptop?") go to the fast text model with those words;
- questions about pictures ("which video shows people behind a green desk?", "where is the dark screen with the filters panel?") go to Gemma 4 on this Mac via Ollama (26B when installed, else E4B) with a marked copy: every control, and on a canvas every word, is numbered with its #ID, so the model can pick a number. For things with no number (a panel, a shape, part of a picture) Gemma gives a position on a 0-1000 scale across and down the picture, its own convention; read that way it lands within about 30 px on a Figma canvas (read as pixels it was 150-230 px off). About 1-3 s once loaded; the first look after a while takes 10-15 s to load the model.
- the look is of the window Swoop is reading, not just the app's biggest window (Edge with two windows once answered about the wrong one).

Where looks go (Menu › Model › Looking with): "Qwen on Groq first, Gemma in between" (the default, fastest) sends a look to Groq's Qwen 3.8 27B (about 0.45 s) when Groq's free allowance has room, which is about one look every 20 seconds, and to Gemma on this Mac at once in between (never waiting on Groq); "Gemma on this Mac only" keeps every picture on the Mac. Gemma E4B (default, 1.6 s, about 9.5 GB of memory) or 26B (about 3 s, 16 GB). With "Keep Gemma loaded while listening", turning Swoop on shows Connecting until Gemma is up (Ollama is started quietly if it isn't running), and turning it off frees the memory. Measured with `Swoop --vision-bench`. With Gemma only, screenshots never leave the Mac; they are never taken of blocked apps. Menu › Model › "Look at the screen": when the task needs it (default), always, never. The last marked capture is kept at `~/Library/Logs/Swoop/last-look.jpg` for diagnosis. While the Mac is locked Accessibility can't see windows, so looks are unreliable then.

**Memory.** "Remember that my manager is Priya" keeps a note across launches (in `~/Library/Application Support/Swoop/memory.md`); every model and planner turn sees the notes. "What do you remember", "forget about Priya", "forget everything". "What did you just do" shows the last request and its steps.

**Status chip.** While Swoop is listening or working, a small character with a pill and a stop button sits under the notch, like Skydive's, with a one-line caption of the step under way. The character is Swoop's icon come alive: a soft five-lobed lilac shape with two eyes, all motion on critically damped springs, so every change starts from where it is. It blinks and glances about, and looks at your pointer when you move it; while you talk it looks around, tilts its head and swells with your voice; while it works its eyes go up to one side and its lobes turn; say "thank you" or "nice work" and it smiles (^ ^) and hops; after 10 seconds of quiet it closes its eyes, dims and breathes slowly with a "z" drifting off, and wakes with a blink when you speak. `Swoop --face-demo` plays every mood on the real chip at the top left; `Swoop --face-sheet <png>` renders a filmstrip of them. The pill says "Listening", then shows your words as you say them, then "Working". The pill, the caption and everything Swoop writes on screen (answers, notes, written words) sit on a rounded box that stands out from the page behind: white with black text on a dark page, black with white text on a light one (Swoop samples the screen behind, leaving its own windows out). Its motion was studied frame by frame from Skydive and rebuilt from scratch: the blossom breathes and turns slowly, and lights from a muted lilac to a soft violet as you speak (fast in, slow out) and while it works; it springs in out of a blur and squashes away into one; a new word lifts the old one out before rising in while the pill's width springs to fit; boxes are drawn like a pen that pauses at the corner; answer labels rise into focus. Reduce Motion turns the movement into plain fades. `Swoop --chip-demo` plays it all at the top left for recording; `Swoop --tone-sheet <png>` renders the boxes on a dark and a light page. Click the blossom to turn listening off (or on again while a task works); the round stop button stops everything (the task and listening). Drag it to the top left or top right corner if it covers something; it stays there. Menu › "Show Listening / Working with a stop button" turns it off.

**Workshops and meetings.**
- FigJam: "add a sticky saying user research first", "add stickies: onboarding, pricing and support". Swoop uses FigJam's own sticky tool (S), clicks a clear spot on the board, types, presses Esc, and lays several out in a grid; the next batch goes beside the last.
- FigJam's whole toolbar by voice, with Figma in front (tested on a scratch board): "use the marker / hand tool / stamp tool", "add a circle", "draw a diamond saying decide" (square, ellipse, diamond, triangle, rounded rectangle, cylinder), "add text saying Q2 plan", "add a section called Research", "add a table", "connect support to research", "stamp a thumbs up on pricing" (star, heart, question, thumbs up or down, dot, +1), "comment looks good on one". Tools are pressed through Accessibility; the canvas only takes real input, so the click, drag and keys there are real and the pointer goes back afterwards. New things go in the empty spot nearest the middle (a look at the board: dark text, coloured stickies and white shapes count as taken, the grid's dots don't; zooms out once when it's full). Things are found by their words, read off a picture of the board at twice the size. Anything else goes to the step model with FigJam's tool names, and its clicks and drags on any canvas are now real input too.
- Notes: "take a note that we pick option B" adds a timestamped line to today's note in Apple Notes ("Swoop notes · 30 Dec 2026"), written in the background so nothing pops up while you share your screen. "Start taking notes" writes down what you say until "stop taking notes"; meanwhile only Swoop's own commands and "Swoop, …" act, and on a call what you say goes into the note instead of being ignored. "Show my notes" opens it. macOS asks once to let Swoop control Notes.
- Sharing: "share my screen", "share this window", "share my Figma window", "stop sharing", in Teams, Zoom or Webex: the meeting window's Share button, then the screen or that window (Teams also ⌘⇧E). When a control isn't where it's expected, the step model takes over.
- Opening files works as before: "open the workshop deck".

**Everyday chores (from what Skydive is known for).**
- Finder: "make a folder called Invoices on my desktop", "make Invoices, Photos and Notes folders", "move the PDFs in downloads into Invoices", "tidy up my desktop" / "sort my downloads by type" / "tidy up this folder" (Images, Screenshots, Screen Recordings, Videos, PDFs, Documents, Spreadsheets, Presentations, Audio, Archives, Design Files; anything else stays put). Done directly, so it is exact and instant, then shown in Finder; "undo that" puts every file back. Never touches folders, hidden files or anything outside that folder. "This folder" is Finder's front window (macOS asks once to let Swoop control Finder).
- Apple Shortcuts: "run my Morning shortcut", "run the shortcut called Log water" (the closest name wins).
- Assistants: "ask ChatGPT for three names for a coffee shop", "ask Claude how to center a div" (also Gemini, Copilot, Perplexity): the app or site comes up, the question goes into its box, Return sends it.
- Watching: "tell me when Mira replies", "let me know when the export is done", "keep a lookout for new messages". Swoop reads the app every 2 seconds for up to 30 minutes; when it shows up, a soft pop (no chimes; off with Swoop's sounds), a line under the blossom and a box around it. "Stop watching" ends it. (Skydive cannot run unattended checks at all.)
- Action speed: "go slower" (Deliberate: a pause after each step so people can follow, good on a shared screen), "normal speed" (Balanced), "go faster" (Fast, the default). Also Menu › Action speed.

**What you point at.** Swoop reads the thing under your mouse pointer (the tab, link, row or button, not a scrap of text inside it). "What is this?", "how much is that?" answer about it; "close this tab" closes the tab you point at; "open this" opens it (a Finder file with a double-click, a link or button with a press); "copy this" copies its text; "select this" picks it. A box flashes around it first so you see what Swoop took "this" to mean. The step model is told about it too.

**Talking back, on screen.** Swoop answers you in the same rounded box as its answers (white with black text on a dark page, black with white text on a light one), just under the chip, gone after a few seconds: "can you hear me?" → "Hi, I can hear you."; also hello, thanks, how are you, mic check, "what can you do", and anything the model says back. Out loud too when Talk back is on. When something can't be finished, it says so and where it got stuck ("I couldn't finish that · stuck at: …"), never a half-done task without a word.

**Spotify.** "Play Starboy", "play the song Blinding Lights on Spotify", "play something by Drake": Swoop searches Spotify with just the song's words, waits until the results are that search's, takes the first song's own Spotify ID from its link and has Spotify play exactly that (macOS asks once to let Swoop control Spotify; without it, the song's own Play button is clicked), then checks Spotify says it is playing that song. About 1.1 s. "Play the first song" with Spotify in front plays the first song showing. If it can't, it says so instead of clicking around.

**Your input comes first.** While a task runs, Swoop waits for you to pause typing or clicking before its next click or keystroke (Skydive's quiet period, up to 4 s), and ⌘⇧. stops it (only while it is running, so ⌘⇧. still reaches your apps otherwise). The model can draw too (`circle #ID`, `arrow #ID "label"`, `write #ID "text"`, `note #ID "text"`, `erase`), and it is told to teach by talking and marking together.

**Talking.** Off by default (say "talk to me" or use Menu › Talk back to turn it on; "don't speak" turns it off). When on, Swoop answers out loud in the best English voice your Mac has (Premium, then Enhanced; add one in System Settings › Accessibility › Spoken Content). Speech never holds up the work: it talks while it clicks and draws. If the sound goes to your Mac's speakers, Swoop ignores what the mic hears while it talks (so it never obeys itself); with headphones, start talking and it stops to listen. Menu › Talk back: never (default), when I talk to it, or always.

**At the same time.** Volume, playback, brightness, dark mode and erasing need no window, so while Swoop is busy with something else they run at once, beside it, instead of waiting or cancelling it ("turn it down" while it is typing an email).

**Mac controls, without a model.**
- Files through Spotlight: "open the gamification deck", "open my resume pdf", "show the budget sheet in Finder", "open my latest download". "Search Finder for invoices" opens Finder, starts a search and types the words, like a person would.
- Settings: "dark mode", "light mode", "lock my screen", "take a screenshot" (also "of an area" or "of this window"), "turn off the display", and "open bluetooth / wi-fi / sound / displays / battery / keyboard / notifications / focus / wallpaper / dock settings". Privacy and security panes are never opened. Dark mode asks once for permission to control System Events.

`Swoop --island-sheet out.png` renders the island states and the marks offscreen.

## What it understands without a model

- **Shortcuts:** new tab, close tab, next/previous tab, go back/forward, reload, zoom in/out, undo/redo, copy/paste/cut, select all, save, find, address bar, reopen tab, full screen, minimize, quit (asks first), scroll to top/bottom, bold/italic/underline, print, settings.
- **Keys:** "press command shift T", "hit enter", "press cmd+l".
- **Scrolling:** "scroll down", "scroll up a lot", "page down", then "again" / "a little more".
- **Apps and sites:** "open Safari", "switch to chrome", "open settings", fuzzy for speech slips, "go to youtube dot com", "google best ramen in dubai".
- **Targets:** "click Send", "press Add contact", "double click Mira", "select Theo Brandt", "check remember me".
- **Typing:** "type hello" finds the input by itself: the focused editor, else the message box, else the largest visible field (never a search box, password field or a name inside a list row). In web pages and web-based apps (Teams, Slack, Gmail) it types real keystrokes, one per character, and waits until they land, because those apps ignore text inserted any other way. "Type a message to Maya" or "write a new email to …" describe something to compose, so they go to the model; quote the text to type it literally.
- **Volume and media:** "turn the volume down", "louder", "mute", "next song", "pause", "make the screen brighter".
- **Search:** "search for Mira", "find Mira in Directory" (opens the app first), "find pricing on this page".
- **Pointing:** "where is the export button", "show me where settings is", "point to Send".
- **Chains:** "open Safari then new tab and search for cats".

Anything else ("reply to Anna saying I'll be late", "how do I turn on dark mode") goes to the model, which can also point (`point #ID "label"`) instead of acting.

## The model path

- **Local by default when you have Ollama:** with no API key, Swoop picks your fastest local model that plans well and keeps it loaded. On this Mac `gemma4:e4b` gives its first command in **63-69 ms** (gemma3:4b 72-137 ms, qwen3:14b 341 ms), all on the Mac. Small models can still plan multi-step tasks in big apps badly (it fumbled a new Outlook email); a larger local model or Claude is better there.
- **NVIDIA's hosted models** (build.nvidia.com key, **Set NVIDIA API key…** or `Swoop --set-nvidia-key`): on a realistic mail window (`Swoop --model-bench`, invented data, fresh #ids every run so nothing is cached), Nemotron 3.5 Lightning gave its first command in a median **0.52 s** (p90 1.9 s, 8/9 right) against 2.0 s for gemma4:e4b and 2.8 s for gemma4:26b on this Mac. Only the element list goes to NVIDIA; screenshots stay local. If NVIDIA errors, rate limits or stays silent for 6 s before any command, that turn runs on local Gemma instead.
- **Claude** when you add an API key: Opus 5.5 at `effort: low` with server-side refusal fallbacks, Sonnet 5.5, or Haiku 5.5 with thinking off. "No model" keeps everything to the instant grammar.
- Each turn is one small, fresh request: task, what is already done, element list (`#12 button "Send" @x,y wxh`). The system prompt is byte-stable and cached.
- A window screenshot (JPEG, at most 1280 px) only when the window has fewer than 6 readable controls, or always/never from the menu.
- Usage meter: tokens per run in the bubble and run log, today's total in the menu, optional `dailyTokenLimit` in `config.json`. (Usage drain is the top complaint about Skydive.)
- API keys (Anthropic, NVIDIA, Groq) live in `~/Library/Application Support/Swoop/keys.json`, readable only by your account (0600) and excluded from backups, or come from `ANTHROPIC_API_KEY` / `NVIDIA_API_KEY` / `GROQ_API_KEY` in a terminal. Not the Keychain: it asks for the Mac password again after every update of a self-built app. A key saved by an older Swoop is moved from the Keychain the first time it is needed.

## Safety and privacy

- Return in a chat or mail composer (Teams, Slack, Outlook, WhatsApp, ChatGPT and the like) sends, so Swoop never presses it, or types a new line there, unless you asked to send ("send it", "press enter", "submit"). "Delete the message" and "erase the sentence" empty the field instead.
- A model step that would type words you did not say is held back (unless you asked for something to be written).

- **Asks only about money and the irreversible** (default): pay, buy, order, checkout, transfer, subscribe, donate, permanent delete, empty trash, erase. Everything else just happens: sending, posting, ordinary deletes, quitting, Return in a chat box. "Send it" presses the Send button (Return if there is none). For the stricter setting, pick "Ask first: also sending, deleting, quitting" in the menu. The confirmation takes the keyboard so Return never leaks to the app, and it times out to "no".
- **Passwords and verification codes are handed back.** Swoop focuses the field, then says "Your turn". It never types into password or code fields, and refuses text that looks like a card number or key.
- **Apps it never touches:** password managers by default; add any app from the menu (**Never touch "App"**). Skydive has no per-app exclusion.
- Screen text is treated as data in the model prompt. Voice stays on the Mac (on-device recognition). Spoken replies, when on, are synthesized on the Mac.
- Esc twice stops a request in progress, a pending confirm or speech; when Swoop is idle it does nothing, and hands-free keeps listening. In Drive, any physical input wins.

## Compared with Skydive and Freefall

From a sourced survey of OpenAI's pages, reviews and user reports (December 2026).

| | Skydive | Freefall | Swoop |
|---|---|---|---|
| Model | GPT-6.1 Terra only (sd-fast) | any | NVIDIA Nemotron, Groq GPT-OSS, local Ollama, or none |
| Common commands without a model | no | shortcuts, scroll, open, type | also targets, fields, search, pointing |
| Acts without taking your mouse | no | yes | yes (default) |
| Show me where / point | yes | yes (Guide) | yes (Guide mode, "where is") |
| Confirms send / delete | yes (pay undocumented) | yes | yes, plus pay, buy, quit |
| Hands passwords and 2FA back | yes (reported) | no | yes |
| Per-app exclusion | no | Private mode (one app) | blocked-apps list |
| Usage controls | none (complaint #1) | none | per-run meter, daily total, optional cap |
| Spoken replies | no | yes (off by default) | yes (off by default) |
| Invocation | always-on listening, ⌃Space | hold ⌃Space | double-tap right ⌥/⌘ for hands-free, ⌃⌥Space to type |
| Answers questions on screen | box + large label | no | box + large label (~1.2 s) |
| Memory across sessions | shared notes, reset | no | remember / forget / what do you remember |
| Waits while you type or click | yes (quiet periods) | no | yes (up to 4 s) |
| Status while working | blossom + Listening/Working + stop | pill | blossom + Listening/Working + stop, draggable |
| Stop | Stop, Esc twice, ⌘⇧. | Esc | chip, Esc twice, ⌘⇧. |
| Published latency | none in ms | six-clock logs | per-step ms in the bubble and log |
| Other agents can drive it (MCP) | no (requested) | yes | yes, through the running app's safety gate |

Not in Swoop: a continuous video feed of the screen (Swoop looks on demand instead, and keeps pictures on the Mac), remote Macs, task recordings, holiday decorations, Windows.

### Watched side by side (29 December 2026, same Mac, same Edge window)

Skydive 26.1222 was driven by voice and recorded; Swoop ran the same requests.

| Request | Skydive | Swoop |
|---|---|---|
| "Open YouTube in Microsoft Edge and search for Dude Perfect" | about 15 s (Spotlight, address bar, YouTube's search box) | 1.3 s (the same steps) |
| "Show me where the filters button is" | about 9 s, cyan box | 0.12 s, cyan box |
| "How many subscribers does this channel have?" | about 7 s, box + "63 million subscribers" label | 1.2 s, box + "63 million subscribers" label |

What Skydive showed: a blossom under the menu bar with "Listening" or "Working" and a stop button; its own outlined pointer where it acts while yours stays put; plain cyan hand-drawn boxes; answers as large white-on-black labels; marks kept until the next request; no spoken replies.

## Use it from other agents (MCP)

Claude Code, Codex, Cursor or any MCP client can drive Swoop. The client starts `Swoop --mcp`, a thin stdio relay; because macOS does not give a client's child process Accessibility, the relay forwards each tool call over a private Unix socket (`~/Library/Application Support/Swoop/agent.sock`, mode 0600 in a 0700 folder, caller uid checked) to the running Swoop app. Everything goes through Swoop's own mode, confirmations, password hand-off and blocked-apps list, and the companion shows which agent is acting. If Swoop is not running, the relay starts it in the background.

| Tool | What it does |
|---|---|
| `swoop_status` | Mode, front app, permissions, model |
| `swoop_observe` | The window's controls as `#ID kind "label" @x,y wxh`, for any running app (it need not be in front) |
| `swoop_act` | Exact command lines (`click #3`, `type #50 "text"`, `press cmd+t`, `point #7 "label"`), in order; the calling agent is the planner |
| `swoop_do` | A plain request ("search for Mira") through Swoop's own pipeline, reusing the last observe as its read-ahead |
| `swoop_screenshot` | JPEG of the window (needs Screen Recording) |
| `swoop_stop` | Stop everything |

Every acting tool takes `dry_run`. An agent can make a run safer than your mode, never riskier. Turn it all off with **Let agents use Swoop (MCP)** in the menu.

Measured from a plain MCP client against the separate test app: observe 63-68 ms (52 controls), `swoop_act` click + type 17 ms on the Mac, `swoop_do` "search for Theo" 35 ms round trip with the field focused in 0.36 ms.

Add it to Claude Code (the menu item **Copy Claude Code setup command** puts this on the clipboard):

```bash
claude mcp add swoop -- "$HOME/swoop/build/Swoop.app/Contents/MacOS/Swoop" --mcp
```

Codex (`~/.codex/config.toml`):

```toml
[mcp_servers.swoop]
command = "/Users/YOU/swoop/build/Swoop.app/Contents/MacOS/Swoop"
args = ["--mcp"]
```

## Contributing

Only the maintainer pushes to `main`. Everyone else, people and their coding agents alike: make a branch
(`<your-name>/<topic>`), push it, and open a pull request into `main`. Never push, force-push or merge to `main`
yourself. Keys (Groq, NVIDIA) stay on your own Mac in Swoop's private key file and are never committed.

## Build and run

Needs macOS 14+, Xcode or the Command Line Tools (Swift 6).

```bash
cd ~/swoop
./build.sh
open build/Swoop.app
```

Grant **Accessibility** (required), **Microphone** and **Speech Recognition** (voice), **Screen Recording** (only for screenshots on the model path). The bundle is signed with a fixed designated requirement, so grants survive rebuilds.

**The app.** Swoop sits in the Dock like Skydive, with its own icon: the same character, on deep purple. The menu bar icon is the character too (eyes open while it listens, shut while off). On first launch a short welcome shows how to wake it, then sets it up one step at a time: Accessibility and Screen Recording (System Settings opens at the exact privacy pane; drag the Swoop icon into the list), microphone and speech, the Groq and NVIDIA keys, and installing the Gemma vision model through Ollama with progress (Console › Overview › Show onboarding brings it back). Right-click the Dock icon › Open Console for API keys (added, replaced or removed through masked dialogs; never shown), permissions with live status, models, behaviour, and updates: "Check for updates" fetches this checkout's branch from GitHub and "Update and restart" fast-forwards it, rebuilds and relaunches (it only reads from GitHub, never pushes, and stops if there are uncommitted local changes). The Dock icon shows its mood too (asleep while Swoop is off or after 10 quiet seconds, awake while it listens, thinking while it works, smiling when thanked), moving only when the mood changes. `./build.sh` also links it into `~/Applications`, so Spotlight and Launchpad find it. Click the Dock icon to start or stop listening; you stay in the app you were in. Right-click it for Start/Stop listening, Type a command, Open run log and Hide from the Dock. Settings stay in the menu bar menu, where "Show Swoop in the Dock" brings it back. The icon is drawn in code: `open -n -W build/Swoop.app --args --app-icon Resources twist:eyes` redraws `Resources/AppIcon.icns`; `--icon-options <png> [shape:mark,...]` renders a board of shapes and marks to compare.

```bash
swift test                                              # grammar, grounding, checks, parsing (88 tests)
build/Swoop.app/Contents/MacOS/Swoop --bench            # decision-path benchmark
open -n build/Swoop.app --args --e2e                    # real-app self-test, results in ~/Library/Logs/Swoop/selftest.txt
build/Swoop.app/Contents/MacOS/Swoop --buddy-sheet ~/Desktop/buddy.png
```

## Code map

| File | What it does |
|---|---|
| `Sources/SwoopCore/Instant.swift` | The no-model grammar, including pointing phrases |
| `Sources/Swoop/ModelBench.swift` | Model benchmark on an invented mail window: first-command time and whether it is right |
| `Sources/SwoopCore/Ledger.swift` | Window stamps and the step ledger (look before acting, reconcile instead of replay) |
| `Sources/SwoopCore/Grounder.swift` | Label to control matching: memmem fast pass, fuzzy pass only on a miss |
| `Sources/SwoopCore/LineParser.swift`, `Stream.swift` | Model command lines, SSE decoding, token usage, timing |
| `Sources/SwoopCore/Prompt.swift`, `Risk.swift`, `Keys.swift`, `AppMatcher.swift` | Prompt, safety gate, chords, app names |
| `Sources/Swoop/AX.swift` | One-pass tree read, batched reads, presses dispatched without waiting on the app |
| `Sources/Swoop/Executor.swift` | AX actions and CGEvents per mode, per-call timing trace |
| `Sources/Swoop/Agent.swift` | Orchestration, Guide, hand-offs, blocked apps, model turns, usage, run log |
| `Sources/Swoop/Buddy.swift`, `Overlay.swift`, `Panels.swift` | The companion and its expressions, bubble, command bar, confirmation |
| `Sources/Swoop/Island.swift`, `Ink.swift`, `Sheet.swift` | The island at the top centre, hand-drawn marks, the preview sheet |
| `Sources/SwoopCore/Extras.swift`, `Sources/Swoop/Files.swift` | Grammar for drawing, files and Mac settings; Spotlight search and system controls |
| `Sources/Swoop/Speech.swift`, `Support.swift` | Push-to-talk with mic level, config, Keychain, usage, spoken replies |
| `Sources/Swoop/MCP.swift` | MCP stdio relay, app-side socket server, tool handlers |
| `Sources/Swoop/Diagnostics.swift`, `Bench.swift` | Self-test app, benchmark, expression sheet |
