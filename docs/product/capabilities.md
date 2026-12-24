# What Pace Can Do

## Start with the public preview

[Pace 0.3.21](https://github.com/HeyPace/pace/releases/tag/v0.3.21) is available
for Apple Silicon Macs on macOS 26 or later.
[Download the free preview](https://heypace.app/download/) and
[try the sample request](https://heypace.app/download/#first-prompt) during setup.

After setup, open Pace from the menu bar and type into the notch.
Grant Microphone access to hold **Right Option** and
speak. Both inputs appear in the same chat. Reply to a message to start a
thread, use the composer to queue or stop a request, and open **Usage** from
the chat options to review latency and failures. Physical microphone and
hotkey verification is [tracked separately](https://github.com/HeyPace/pace/issues/259).

| Try asking | Setup and result |
| --- | --- |
| “What does this message mean?” | Enable **Read My Screen** for the current view. Screen Recording permission allows capture. |
| “Point to the export button.” | Pace can point at a visible target. App control also needs actions enabled, Accessibility permission, and approval where required. |
| “Show me a rotatable 3D airplane.” | Rotate the figure, select a part, or play a guided lesson with a supported local voice. Close the diagram to stop its narration. |
| “Show my to-do list.” | Grant Reminders access to list and manage tasks in Apple Reminders. |
| “Add a Power called Greeting that plays thank-you-dance for four seconds and says thank you.” | Save a reusable behavior and find it under **Powers** in the chat header. Pace offers a confirmation when an unclear spoken name has a plausible match. |
| “Resume my coding session and summarize the README.” | Give a retained Codex thread a new task in its workspace. Start or resume requires Codex consent and action approval. |
| “Start meeting mode.” | Enable meeting automation and grant capture permissions for the tracks you want. Transcription and note synthesis run on the Mac. |

The sections below cover opt-in capabilities and source-level behavior that can
depend on your enabled models, tools, or permissions.
For the implementation contracts behind these examples, see the
[runtime traces](../knowledge/learnings/runtime-traces.md).

Pace's abilities split into two layers: **tools** (discrete actions it executes)
and **capability classes** (whole behaviors that aren't single tools). The tools
are the canonical, drift-checked list; the classes are the surrounding system.

`docs/architecture/overview.md` is the system map. This page is the user-facing "what can
I ask it" reference.

## Tools (the action catalog)

The local tools live in `PaceToolRegistry.localTools` and are surfaced,
in the **Powers** catalog. Built-in actions, saved Powers, installed workflows,
and configured connections are searchable in the chat header.

Grouped:

- **Screen control** — click, double-click, scroll, type text, press keys, snap window
- **Apps & web** — open app (`open_app`), open URL (`open_url`), open Messages, open/reveal in Finder
- **System** — volume, brightness, Music control, read clipboard, undo last edit
- **Productivity** — Calendar read/create, reminders, Apple Notes (create/append/search), Mail draft, Things to-do, run a Shortcut
- **Text editing** — dictate into the focused field, voice-edit selected text ("make this more concise")
- **Utility** — start a timer, download a file to ~/Downloads, record/run a saved flow, call an MCP tool

Multi-action commands use the v10 envelope’s `payload.calls`. Codex computer-use turns can observe, act, and re-plan across steps until completion.

## Capability classes (beyond tools)

**Native interaction surfaces** — first launch opens a skippable three-scene
journey: Pace's local signal, three live macOS permissions, then one editable
typed or spoken request sent through the same real request and approval path as
everyday use. A real response or completed action hands off into the persistent
Living Notch signal; blocked and failed turns remain visible without a fake
success moment. On a notched MacBook, the idle surface exactly matches the
camera housing and adds compact state and signal wings beside it on hover or
while Pace is active. On click, the same clipped surface extends equally left,
right, and downward to reveal the complete quick panel. Pace
does not draw a fake notch on other displays; the global shortcut still opens
the centered quick panel. The physical camera-notch controls remain available
when work moves to an external display; chat follows the selected working display.
Everyday use stays in the notch and present-turn quick panel. Durable work,
history, privacy, customization, and help live in one searchable, resizable
Command Center that shows at most four primary choices per group and places
advanced integrations behind progressive disclosure. It remembers the last destination. Blue means the active turn
is local; amber explicitly marks an enabled off-device planner boundary. All
cinematic travel has a Reduce Motion alternative, and the introduction can be
replayed from the Command Center without clearing permissions or data.

**Understanding the screen** — describe what's on screen, answer questions about
it, or point to a named element. With Read My Screen enabled, Pace can gather a
screenshot, OCR, and Accessibility context. A configured local VLM or a
consented external planner can help interpret the view.

**Interactive visual explanations** — ask “show a rotatable 3D airplane and
explain its parts” for a detailed native conceptual aircraft directly over the
desktop. Drag to orbit, zoom, select physical surfaces and move its flight
controls. Native conceptual templates also cover the F-35B lift system and a
Raspberry Pi 5 camera connector, including selectable assemblies and illustrative
nozzle/latch/ribbon movement. These models teach mechanisms and are not exact CAD.
For token and matrix explanations, bounded native arrays show the actual authored
values rather than a screenshot. Optional guided lessons reveal parts or rows,
focus a precise assembly and narrate one step at a time using the selected local
Apple or Kokoro voice. Back, Play/Pause and Next remain available; dragging,
zooming or selecting a part pauses. Play restarts the current step. Muted lessons
are manually stepped. Other selected voice backends keep ordinary speech and manual steps when exact playback completion is unavailable. Written captions and spoken steps share conversation history; iPad-originated explanations stay silent on the Mac and retain their written reply.
Other objects can be authored by the planner using bounded solid and
triangle-mesh geometry. Explicit flowchart requests retain the 2D node-and-connection
renderer. Click a part to read its
local explanation; “Explain this” continues through the normal selected-planner
conversation. Voice follow-ups can replace the figure while retaining stable
part selection. The figure remains across later turns. Closing it, resetting the conversation,
changing planners or turning off Read My Screen clears its context.
Escape while hovering the diagram, the close control, or “close the diagram”
dismisses it. Flowchart gaps stay clickable in the underlying app; the transparent
3D object's bounded interaction area receives its orbit and selection gestures.
Geometry is typed data, with native rendering rather than model-authored executable
code or remote assets. The aircraft demonstrates control movement; it is not a
flight simulation or a certified aircraft model.
Self-contained questions do not capture the screen. Explanations of a page,
image or code on screen require Read My Screen and use the existing screen path.
Codex/cloud planning still requires the selected tier's consent and audit path;
rendering, selection and saved conversation storage remain local.

**To-do List** — say or type “Show my to-do list,” “Add task Renew passport,” or
“Complete task Renew passport.” Pace uses Apple Reminders. New tasks go to the
default Reminders list. Qualify a name shared across lists with “in list [name].”
Pace asks macOS for Reminders access on first use. If you previously declined,
change access in Pace Settings → Permissions.

**Image generation** — with Codex selected and its existing off-device consent
accepted, ask “generate an image of a blue mug.” Pace uses the authenticated
installed Codex CLI's native image tool and shows progress and the finished image
directly over the desktop. Zoom in, zoom out, save through the native Save dialog,
or close to cancel. A follow-up such as “make the image yellow” edits only the
active Pace-generated image. Failed follow-ups keep the previous image visible.
Creating an image replaces the active interactive diagram; showing a diagram
closes the image. Images are raster artwork and cannot rotate like a 3D figure.
Self-contained requests and active-image follow-ups do not capture the screen.
Using a page or other screen content requires Read My Screen. Generation is
explicitly off-device (amber indicator and local audit); image files and saved
conversation remain local. Changing planner, revoking consent, resetting the
thread or closing the image clears its active context.

**Knowledge & chitchat** — pure-knowledge questions ("what is HTTP?") route to a
fast text-only planner with no screen capture; chitchat gets a canned instant
reply. Routing is `PaceIntentClassifier`.

**Memory** — three distinct layers:
- *Durable preferences* — "remember my preferred browser" (`PaceLocalMemoryStore`)
- *Episodic memory* — lasting facts extracted from turns, surfaced across sessions
- *Conversational thread memory* — this-conversation coherence (see [conversation-model.md](conversation-model.md))

**Time / journal recall** — "what did I do today?" answers from the screen-watch
and app-usage journals (`PaceScreenWatchJournal`, `PaceAppUsageJournal`).

**Local retrieval (RAG)** — grounds answers in your own Calendar, Mail, Notes,
Contacts, Reminders, explicitly-chosen file folders, and past Pace turns
(`PaceLocalRetrieval`). Each source is permission-aware and individually
toggleable; nothing is crawled without an explicit root.

**Modes** — push-to-talk (the floor), always-listening / "hey pace" wake word,
barge-in (interrupt mid-speech by speaking, with echo rejection during TTS
playback), watch mode (observe the screen and emit change events), meeting mode
(capture system audio excluding Pace's own output), in-window chat (text instead
of voice).

**Always-On Companion Mode (default OFF)** — the local evidence/world-model,
memory, and silence-first intervention policy are implemented. Typed evidence
can promote into episodic, semantic, spatial, and routine records; a routine
requires three unique supporting observations. Existing ambient/watch sources
and the production low-rate AVFoundation/Vision camera source emit only
non-identifying person presence and conservative matches for explicitly taught
local Vision feature prints. Ambient voice uses a local pre-STT
Core ML gate that uses the bundled `PaceWakeWordClassifier` with exact labels
`hey_pace` and `background`; missing or invalid assets fail closed before STT.
Accepted wakes enter the bounded conversation path. Silent cards and spoken
interventions are separately default-off; both flow through intervention policy
and speech also passes the live restraint/cooldown path. Hardware and manual
`Cmd+R` acceptance remain unmeasured release follow-ups, not passed checks. See
[companion-mode-privacy.md](companion-mode-privacy.md) for capture, retention,
local-only, correction, and threat-model details and
[companion-mode-dogfood.md](companion-mode-dogfood.md) for acceptance thresholds.

**Proactive surfaces (all default OFF)** — posture watch, focus-fatigue nudges,
calendar pre-meeting nudges, watch-mode observation nudges, the weekday morning
brief. Every one flows through `PaceRestraintGate` (stays silent during a
call / when you're actively typing).

**External integrations (MCP)** — Peekaboo provides optional OSS Mac observation and app-scoped computer control through the existing MCP settings catalog. Its own macOS permissions and Pace’s Read My Screen setting gate screen control. Beyond that, anything a configured Model Context Protocol
server exposes. Configured via `~/.config/pace/mcp-servers.json` or the one-tap
catalog in Settings → Connected apps & tools (Peekaboo, Playwright, filesystem, fetch, applescript, composio, and Linear read-only OAuth; custom servers use live tool schemas).

**Automation (all default OFF)** — four opt-in automation surfaces in Settings →
General → Automation:
- *Meeting mode* — captures system audio (excluding Pace's own TTS) via SCStream
  so Pace can listen during calls. Voice: "start meeting mode" / "stop meeting
  mode" (`PaceMeetingModeController`).
- *Cron scheduling* — persistent read-only recurring tasks with exact intervals or daily local times, pause/enable controls, next-run status, and results. Missed runs coalesce and active tasks do not overlap. Text or voice: "every 30 minutes check my calendar" (`PaceCronScheduler`).
- *Dynamic plugins* — user-installed shell-command tools from
  `~/Library/Application Support/Pace/plugins/`, with planner-powered auto-repair
  of failed commands (`PaceDynamicToolRegistry`).
- *Background agents* — persistent read-only summaries, drafts, and cited research. Tasks exposes results, cancellation, and retry from the beginning after interruption. Text or voice: "in the background, draft a reply to..." (`PaceBackgroundAgentRunner`).

**Automatic model selection** — In the chat planner menu, choose **Auto · Glimmer + off-device Codex** after installing Glimmer and selecting Codex as the CLI provider. Short, standalone everyday questions can use local Glimmer. Contextual questions, screen requests and complex planning can go off device with consent. Choose **Muse Glimmer 1.5 · Local** for local planning.

**Combine Powers** — Say “compose power Morning from Greeting then Briefing” with two to eight exact names or IDs from “list powers”. Typed automations, conditional programs, JavaScript and other linked Powers work together. Skills, recordings, Shortcuts and provider tools still run separately.
Say “preview power Morning” to inspect the steps for the current conditions, then “run power Morning” to run with the usual action controls. A run evaluates conditions again before starting. If a component changes, inspect it first and say “recompose power Morning from Greeting then Briefing” to accept its new definition. A disabled or missing component blocks the sequence.

**Powers** — Settings → Powers manages the same saved inventory as chat.
Connections also have their own Settings page under **Connected apps & tools**.
In chat, **Test connection** shows the tools a configured connection advertises,
and **Use in chat** prepares an editable request. Say “list powers”, “show power Thank You”, “create a
power called Thank You that presents thank-you-dance for four seconds and says
thank you”, “update power Thank You: say welcome”, “disable power Thank You”,
“enable power Thank You”, “run power Thank You”, or “remove power Thank You”.
Saved custom automations, programs and flexible skills support these controls;
updates retain a recovery revision and removal archives their owned definition.
Compiled powers and provider-owned workflows show their existing configuration
controls and remain protected. Disabling applies to exact and natural run aliases
and persists across restarts. Enabling keeps all existing permission gates.

**Local expressive media** — Say “show me the thank you dance” or “run power
Thank You Dance” for the protected bundled starter, which keeps its original
animation and configured default voice saying “thank you”. Say “show me the
Japanese greeting” for the separate Japanese Greeting starter with an adult anime
woman and Japanese female speech. That starter requires Kokoro and explicit
Japanese setup with `scripts/start-tts-server.sh --install-japanese`, followed by
restarting a running sidecar using the installer's printed instructions; unavailable
Japanese speech reports failure. Saved custom workflows can
present the same original `thank-you-dance` animation and speak requested text
with local TTS. The animation
preserves keyboard and mouse control, stays visible for one to thirty seconds,
and has an explicit close/“stop media” path that cancels its owned speech. Import
a personal GIF or PNG with “import power media /absolute/file.gif as my-dance”,
then reference `my-dance` while creating a power. Imports are validated and copied
locally; planners receive asset IDs, never arbitrary media URLs or file access.

**Skills** — `.skill.md` files in `Resources/skills/` define reusable multi-step
workflows that are parsed into planner prompts. Voice: "run the standup skill"
(`PaceSkillLoader`).
The app bundles Use Apps, Use Browser, Teach on Screen, Coding Session,
Research and Standup Notes. They reuse the shared planner, tools, approvals
and conversation. Additional user skills load from the local Pace skills folder.
A user skill with the same slug takes precedence over its bundled default.

**Saved powers and installed workflows** — “list my automations” builds a non-persisted local
catalog over bundled typed automations, bounded Pace Programs, recorded flows,
planner-grounded skills, and installed macOS Shortcuts. Each entry discloses
its execution mode. “Run
automation &lt;name&gt;” remains an exact model-free command, while ordinary requests
such as “help me plan my day” or “what does tomorrow look like?” are matched
locally using exact authored aliases. Semantic similarity no longer authorizes
implicit execution: uncertain requests fall through to the selected planner.
Duplicate exact phrases ask which routine the user meant. “Create an automation …” and “teach a skill …” share a
selected, consented planner authoring ladder: fixed typed calls first, a bounded Pace
Program for simple weekday/hour/frontmost-app branches or literal repetition
second, and a planner-grounded skill when the workflow needs live contextual
interpretation. Every program branch validates before persistence; runs flatten
into the typed action pipeline without invoking a model. JavaScript-backed
Powers use a separate bounded runtime that emits validated action descriptions.
Both routes use Pace’s typed tool and approval pipeline. User typed definitions
and programs live in separate Application Support directories. The bundled
entries span Notes templates, Calendar reads, timers, Finder folders,
current-window layouts, bounded media control, weekly review, and end-of-day
reset. Recorded flows, skills, Shortcuts, cron, and background agents keep their
distinct executors. Catalog metadata never enters planner prompts or
conversation memory (`PaceAutomationCatalog`, `PaceUserAutomationStore`,
`PaceUserProgramStore`, `PaceShortcutsAutomationProvider`).

**Apple Foundation Models tool-calling** — when the planner tier is Apple FM,
multi-step tool calls are serialized from the typed `PaceFMTurnResponse.toolCalls`
array into `<tool_calls>` JSON blocks that the existing action parser executes.

**Telemetry** — E2E turn latency, STT latency, VLM latency, and token throughput
are recorded per turn via `PaceTelemetryLog` and visible in the benchmark script
`scripts/benchmark_ttfsw.sh`.

**Entry points** — voice (PTT/wake word), text (chat), and `pace://` deeplinks
(`listen`, `chat`, `watch`, `panel`) from Raycast / Shortcuts.

## What stays on-device

Everything above is local. The only off-device action is `download_file`, which
fetches a user-named http(s) URL into ~/Downloads on explicit command — and the
opt-in cloud-bridge / Direct-API planner tiers, which are consent-gated and
default-off. See `docs/architecture/overview.md` for the privacy posture.

## How a command is routed (fastest → slowest)

1. **Fast path** (`PaceFastActionCommandParser`) — deterministic, no model, no
   screen: open app/URL/known site, media, volume, brightness, undo, window
   snap, common key shortcuts. Sub-200ms.
2. **Automation parsers** — deterministic, no model: installed Shortcuts ("run
   my Morning Routine shortcut"), cron scheduling ("every 30 minutes..."),
   background agents ("in the background..."), meeting mode ("start meeting
   mode"), skills ("run the standup skill"). Routes to the relevant module
   before the planner.
3. **Text-only planner** — pure-knowledge answers, no screen capture.
4. **Screen pipeline** — VLM + planner, for commands that genuinely need to see
   or act on the screen. The VLM is skipped for launch/navigate verbs that don't
   reference an on-screen element (see `PaceTagParsers.transcriptIsLikelyScreenReferential`).

Settings → Agent admin → Raw traces shows, per turn, which lane handled it, the latency,
the raw planner output, the parsed tool calls, and the dispatch outcome.

Typed and voice utility commands include `read aloud <text>`, `read aloud using Kokoro <text>`, `transcribe audio <absolute or ~/path>`, and `check for updates`. WhisperKit base.en and Silero run locally; provision the English model with `python3 scripts/setup-whisperkit.py`. Playwright can navigate and interact with pages through an isolated Chrome session; it does not share the signed-in work profile.

## Agent admin

Open Settings and choose **Agent admin** beside the Pace wordmark.

- **Performance** shows up to 50 completed timed turns in this session. Try a push-to-talk question, finish the response and refresh. Pick a turn to compare overlapping stages. A separate table shows planner latency and screen-element counts from up to 25 voice and chat records across launches. A dash means no measurement. First speech dispatch measures text handoff to synthesis, not audible speech.
- **Reliability** counts recorded failures by subsystem across retained events in the last 24 hours. Use Privacy to inspect off-device activity, Permissions to check access and Local usage to investigate a Power or integration.
- **Evals** tests decoding, observation-only policy, consent, approvals, cancellation and tool ownership without dispatching actions. In the simulation, compare stopping at 240 ms and 350 ms. Ignore the guard to reproduce a late action.
- **Launch learning** is on by default. It stores launch phrase patterns locally and uses them to route repeat requests. Pause it to stop learning and routing, or reset it to clear the patterns and turn it off.
- **Power search learning** is off by default. Enable it to compare the existing search order with whole-word and prefix ranking. Each explicit result use in a multi-result search compares the chosen item's position in both lists. A higher candidate position wins. Equal positions count as ties. After ten decisive choices, nine or ten wins promotes the candidate, six to eight keeps the current order and five or fewer restores the original. Pausing restores the original immediately. Reset also clears the evidence. Only aggregate counts and state are saved by the experiment. Repeat choices and position bias can affect the result.
- **Raw traces** can reveal sensitive prompts and responses. Hiding the viewer leaves the existing trace retention policy unchanged.
