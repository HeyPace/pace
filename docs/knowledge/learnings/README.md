# Pace learning roadmap

Trace a Pace feature from something you can try in the app to the code that
implements it. Use the [capability guide](../../product/capabilities.md) for
release availability, setup, and example prompts.

Start with the [Agent Lab](agent-lab.md) to break and repair a simulated turn, then test the same boundary in Swift.

Use the [Pace 0.3.21 runtime traces](runtime-traces.md) for call paths,
wire types, cancellation races, recovery, and the exact Swift test suites.
See [how Pace calls Codex and APIs](planner-transports.md) for process
arguments, HTTP payloads, credentials, and provider-specific completion rules.

## Start with a real turn

| Try this | Follow it in the code |
| --- | --- |
| Type “What does this message mean?” with **Read My Screen** enabled, then turn screen reading off and ask a self-contained question. | [One turn end to end](../../architecture/how-it-works.md) and [screen context](screen-and-vision.md) show where the request picks up local context and where planner choice matters. |
| With Microphone access, hold **Right Option**, release to send, and compare the transcript to what you said. | [Audio pipeline](audio-pipeline.md) follows the key event, capture, and voice output. [Physical release verification](https://github.com/HeyPace/pace/issues/259) is still open. |
| Ask for a rotatable airplane, select a part, start its lesson, and close the diagram. | [Interactive teaching diagrams](screen-and-vision.md#interactive-teaching-diagrams) follows validation, native rendering, and narration cancellation. |
| Save a greeting Power, find it in chat, and run it by name. | [Skills and automation](skills-and-automation.md) explains how the catalog resolves a name and how different Power formats reach the action executor. |
| Resume a Codex coding session in a disposable workspace. | [Retained coding sessions](actions-and-accessibility.md#retained-coding-sessions) follows workspace identity, process ownership, and resume. |
| Record a short meeting with your own test audio, then compare the notes against the transcript. | [Audio pipeline](audio-pipeline.md) covers the two tracks, speech boundaries, and recovery. [Meeting note profiles](skills-and-automation.md#meeting-note-profiles) explains how sections are selected. |

## How to read this

The topic pages identify the mechanisms and where to inspect them:

- **What** — one sentence.
- **Why here** — one sentence on the role it plays in *this* project.
- **Where** — the file / type to open in the codebase (line numbers drift; the
  symbol name is the durable anchor).
- **Source** — the canonical external doc/paper/repo. When the concept has a
  definitive external source we do **not** re-explain it — follow the link.

Concepts are **not** duplicated across pages. If page A needs a concept that
lives on page B, it links there with a one-line pointer.

## Pages

| Page | Covers |
| --- | --- |
| [Runtime traces](runtime-traces.md) | Entry points, state guards, action envelopes, persistence boundaries, and reproducible checks |
| [Codex and API calls](planner-transports.md) | CLI stdin/stdout, app-server JSON-RPC, Chat Completions and Responses SSE, consent, and fallback |
| [`new-things.md`](new-things.md) | **Foundational frameworks** — Apple FoundationModels, MCP, WhisperKit, Kokoro/mlx-audio, ScreenCaptureKit, Accessibility API, LM Studio (+ JIT loading/idle-unload keepalive), BM25, `@Generable`, constrained decoding (`response_format: json_schema`), loopback-guard, speculative planner race |
| [`memory-and-retrieval.md`](memory-and-retrieval.md) | Two-tier thread memory, rolling FM summary, episodic facts, local retrieval + embedding rerank, CoreSpotlight mirror, journals |
| [`screen-and-vision.md`](screen-and-vision.md) | VLM element maps, screen diffing, watch mode, Set-of-Mark click recovery + mark-reading measurement, Vision OCR + NSDataDetector, ambient context |
| [`actions-and-accessibility.md`](actions-and-accessibility.md) | Tool registry, plan-act-observe loop, AX vs CGEvent, approval/risk policy, undo mutation log, deeplinks, App Intents, `download_file` |
| [`audio-pipeline.md`](audio-pipeline.md) | Push-to-talk CGEvent tap, streaming sentence TTS, barge-in VAD, wake word, two-track meeting capture, turn segmentation, RIFF crash repair |
| [`planning-and-latency.md`](planning-and-latency.md) | Intent classifier, planner tier picker, RAM budgeting for co-resident models, latency budget/TTFSW, restraint gate, thermal advisor |
| [`skills-and-automation.md`](skills-and-automation.md) | Teachable `.skill.md` skills, recorded flows, recipes, meeting-note profiles, voice command parsers + chain-precedence lesson, cron scheduler, consent-gated background automation |
| [`proactive-surfaces.md`](proactive-surfaces.md) | Proactive nudge framework, morning triage, focus-fatigue, posture monitor, active-call/IDE detectors |
| [`infra-and-patterns.md`](infra-and-patterns.md) | Loopback endpoint guard, atomic temp-file+rename, Keychain, Sparkle updates, MCP bridge/catalog, `LSUIElement` menu-bar-only, Swift 6 concurrency idioms, CI hardware-boundary lessons |

## Architecture cross-references

- Full architecture prose: the [repository AGENTS.md](https://github.com/HeyPace/pace/blob/main/AGENTS.md), [`architecture/overview.md`](../../architecture/overview.md), and [`architecture/systems.md`](../../architecture/systems.md).
- Per-file reference table: [`development/key-files.md`](../../development/key-files.md).
- Info.plist switches that gate many of these features: [`development/info-plist-switches.md`](../../development/info-plist-switches.md).
