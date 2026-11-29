# pace — PROJECT STATUS

## Build availability

The public download is [Pace 0.3.21](https://github.com/HeyPace/pace/releases/tag/v0.3.21). The published DMG passed Developer ID, notarization, and Gatekeeper checks. It installed and launched in a fresh Apple Silicon macOS 26.5.2 guest. Physical microphone and hotkey verification remains open in [#259](https://github.com/HeyPace/pace/issues/259). See the [capability guide](docs/product/capabilities.md) for what to try.

The optional local completed-turn counter is merged into main. Qualification of a signed build with the counter is tracked in [#259](https://github.com/HeyPace/pace/issues/259).

The engineering snapshot below dates from October 10, 2026.

## Why/What

**Thesis:** macOS menu-bar voice agent with a target of ~500 ms time-to-first-spoken-word (TTFSW), local audio, transcription, speech, and storage, with opt-in Codex/cloud planning. Hold hotkey → speak → Pace reads the screen (optional), reasons with the selected backend, streams TTS, and executes approved macOS actions.

**In scope:** Menu-bar/notch UI, push-to-talk, on-device ASR/TTS/VLM/planner, action executor (AX-first clicks), trust surfaces, episodic + thread memory, watch mode, journals, proactive nudges (opt-in), MCP substrate, typed automation catalog, `pace://` deeplinks, App Intents (Siri/Shortcuts), bundled MLX model supply, marketing site (`website/`), eval gates, pace-tuned model export scaffold.

**Out / parked:** Persistent KV planner backend (blocked on TinyGPT oMLX), grammar-constrained v10 as runtime default (eval-gated), cloud bridge as default tier, hosted monitoring, CI-automated live-app AX smokes.

## Current usability work

Codex can plan foreground action and answer turns immediately after consent,
and author validated reusable automations from natural-language instructions.
Native tools cover browser/profile selection, capture controls, meeting recording,
and interactive Codex sessions in a specified folder in Warp. Screen-grounded
computer use composes screenshots/AX/OCR with Pace's click, type, key, and scroll
executor; Codex turns do not depend on the local VLM. See
[architecture](docs/architecture/systems.md#everyday-desktop-actions-and-codex-sessions).

Pace 0.3.20 was the text-first personal release. Native dogfood verified the
vaultwealth.com Hacker News profile, a persisted four-app work routine, sourced
Codex research, screenshots, command-driven screen recording, meeting notes from
a synthetic speech fixture, TextEdit input and scrolling, and screen explanation
without document changes. Visible pointing now reveals the existing cursor
overlay in mascot mode and restores suppression when pointing ends. Codex-in-Warp
started in the requested directory, manually confirmed by the owner because CUA
cannot inspect Warp. The signed app recognizes Accessibility, Screen Recording,
and Microphone grants. Voice accuracy, hotkey acceptance, and pending microphone
permission cancellation remain outside this non-voice acceptance pass. Detailed
hardware evidence and exclusions are tracked in
[issue #207](https://github.com/HeyPace/pace/issues/207).

The assistant-ready candidate adds persisted read-only background tasks with
results, cancellation, and explicit restart retry; recurring schedules coalesce
missed intervals without overlap. Signed-app acceptance verified delivery,
restart recovery, sourced research, bounded Markdown/RTF/PDF retrieval, source
disablement, and screen explanations without edits. Calendar permission and a
live read through Linear's official read-only MCP endpoint are verified. This
candidate is installed locally; it is not a new public release. Full OSS notices
are bundled under About; see the [dependency credits](docs/development/open-source.md).

## Dependencies

### External

- **Platform:** the public preview requires macOS 26 or later and Apple Silicon. This engineering snapshot used Xcode 26+ and estimated ~12–25 GB RAM with models loaded.
- **On-device models (default vs opt-in):** planner default is Apple Foundation Models (Apple Intelligence Macs) or LM Studio Qwen3-30B-A3B; the bundled in-process **MLX Qwen3-4B planner, Qwen3-VL-4B VLM, and TTSKit Qwen3 TTS are opt-in** (Settings → Models, default OFF). ASR auto-prefers installed WhisperKit base.en, otherwise on-device Apple Speech. TTS uses the configured backend; explicit Kokoro commands start the existing mlx-audio sidecar on demand.
- **Optional cloud:** Direct API BYO-key (Keychain); CLI bridge; Apple Foundation Models tier.
- **Legacy path:** LM Studio optional OpenAI-compatible localhost — `./scripts/setup-local.sh`.
- **Landing deploy:** Cloudflare Pages project `pace`.
- **Release:** GitHub Releases + Sparkle updates with bundled model manifest.
- **License:** MIT — `github.com/HeyPace/pace/releases/latest`.

### Internal fleet

- **Landing standard:** walk `fleet/LANDING_STANDARD.md` before major marketing changes.
- **TinyGPT oMLX:** blocks persistent KV planner backend and grammar-constrained v10 runtime default.

### Stack & commands

| Surface | Stack | Commands |
| --- | --- | --- |
| macOS app | Swift/SwiftUI, Xcode `leanring-buddy.xcodeproj` | Open in Xcode → Cmd+R (**do not** `xcodebuild` — invalidates TCC) |
| Tests | XCTest via isolated DerivedData | `bash scripts/test-pace.sh` — **1737 passed, 3 hardware skips on 2026-10-10 (CI mode, UTC)** |
| Local models | MLX, WhisperKit, TTSKit, Apple Speech | Settings → Models; Sparkle manifest in Info.plist |
| Landing | Astro 5 + Tailwind v4 + Lightning CSS | `cd website && pnpm install && pnpm run dev` (:4321) |
| Deploy landing | Cloudflare Pages project `pace` | `pnpm run build && pnpm run deploy` |
| Eval / smoke | Shell harnesses | `bash scripts/eval-v10-gate.sh`, `scripts/smoke-executor-surface.sh`, `scripts/benchmark_ttfsw.sh` |
| Pace-tuned export | Local JSONL → repo | `bash scripts/export-pace-tuned-turns.sh` |

**Docs:** `AGENTS.md` (canonical agent instructions), `SETUP_LOCAL.md`, `docs/development/key-files.md`, `docs/development/info-plist-switches.md`, `docs/knowledge/learnings/` (learning roadmap — every novel framework/algorithm/pattern), `docs/product/brand/`.

**Pricing posture (landing):** Try (free) / Pace ($29 one-time) / Studio ($5/mo Composio routing). Checkout via `PUBLIC_PACE_CHECKOUT_URL` (mailto fallback until set).

```
Menu bar capsule (PaceMenuBarOverlay) → floating panel + optional cursor overlay
  ├─ Voice: AVAudioEngine push-to-talk, global CGEvent tap
  ├─ ASR: Apple SFSpeechRecognizer default; WhisperKit optional scaffold
  ├─ Screen: ScreenCaptureKit multi-monitor; optional local VLM (LM Studio / MLX)
  ├─ Planner: BuddyPlannerClient — tier picker (Local MLX / Apple FM / CLI bridge / Direct API)
  ├─ TTS: LocalServerTTSClient (Kokoro sidecar) → AVSpeechSynthesizer fallback
  ├─ Actions: PaceActionExecutor — AX press → CGEvent; approval policy; undo banner
  ├─ Memory: PaceThreadMemory (K=4 verbatim + rolling summary, persisted JSON)
  │          PaceEpisodicMemory, screen-watch + app-usage journals (7-day retention)
  ├─ MCP: PaceMCPClient stdio servers from ~/.pace/mcp-servers.json + bundled catalog
  └─ Trust: PaceUndoBanner, reply replay, PaceFailureNarrator, PacePrivacyDashboard
```

**Privacy moat:** "0 bytes sent off this Mac" badge unless off-device tier active (amber capsule tint). Loopback guard on local HTTP endpoints.

**Plan-act-observe:** Up to `AgentMaxSteps` (default 8) with re-screenshot between steps; planner emits `[DONE]` when finished.

## Timeline

- **2026-08-11 — Non-publishing Mac distribution preparation:** Pace can now
  assemble and strictly verify an isolated arm64 Release app without changing
  versions, editing the Sparkle appcast, or publishing. The helper supports an
  explicitly configured Developer ID identity and fails closed when that
  identity is unavailable; the current locally verified app and DMG remain
  ad-hoc signed. CI's native build and tests pass with serial XCTest execution.
  Developer ID signing, notarization, and the physical-hardware release smoke
  checklist remain required before a public DMG release.
- **2026-08-10 — Local automation catalog and programmable skills shipped to
  `main`:** Pace now discovers bundled typed automations, recorded flows,
  installed macOS Shortcuts, prose skills, and validated Pace Programs through
  one local catalog. Ordinary transcripts use deterministic triggers first and
  local semantic routing only when needed; natural-language authoring chooses
  the safest representation that can truthfully express the request. The
  legacy recipe layer was removed. The five completed OpenSpec changes were
  archived after strict validation; release 0.3.20 still requires the hardware
  smoke checklist.
- **2026-08-09 — Native Local Signal Desk overhaul built:** the hardware-derived
  Living Notch is again Pace's primary ambient surface. It matches the physical
  camera housing at idle, adds state and signal wings directly beside that
  housing for hover/active states, and resizes the same clipped window into the
  complete quick panel on click rather than joining a second panel beneath it,
  recalculates across wake/display changes, and does not synthesize a notch on
  unsupported displays. Onboarding now reaches one real typed
  or spoken command through a versioned, resumable three-scene journey; the
  shipped quick panel prioritizes the present turn; and Open Pace plus legacy
  Settings routes reuse one searchable Command Center grouped under Use Pace,
  Activity & Privacy, Customize, and Help, with optional integrations and
  developer controls behind an Advanced disclosure. Shared semantic signal states preserve
  amber off-device disclosure across every transition and honor Reduce Motion.
  Pure state/routing coverage and the full 1676-test isolated suite pass. Xcode
  hardware, VoiceOver, and final visual-owner signoff remain release checks.
- **2026-08-05 — On-device assistant field guides:** added five public guides
  for on-device architecture, screen context, private voice, typed Mac actions,
  and local meeting notes. The same typed registry now drives their visible
  pages, Markdown alternates, canonical metadata, agent catalog, and sitemap.
- **2026-08-05:** Shipped Pace FastPath observation v1 for the native action
  loop. Click verification and screen-dependent agent turns now advance as soon
  as lightweight Accessibility state changes, while retaining the existing
  200 ms and 600 ms bounds as conservative fallbacks. Click verification keeps
  one full AX-tree comparison at timeout, and cancellation now stops both
  polling and later actions in the cancelled plan. Deterministic waiter and
  executor coverage is landed; real-app latency and TCC behavior still require
  the release smoke checklist from an Xcode Cmd+R build.
- **2026-07-31:** Kept the website's download and purchase decisions beside the
  homepage promise instead of below the long architecture proof. The narrow
  hero now stacks its local-mode status, uses a contained display size, and
  keeps both actions visible without horizontal overflow; reduced-motion
  behavior and the existing visual language remain unchanged.
- **2026-07-31:** Completed the website's source-level SEO/GEO contract for all
  22 canonical public HTML surfaces. The sitemap, compact `/api/ai` catalog,
  and 22 Markdown alternates now derive from one route registry; comparison
  Markdown derives from the same competitor data as the HTML pages. The
  changelog is included, non-HTML documentation indexes remain separate data
  resources, and the catalog no longer claims unsupported content
  negotiation. The Linux website CI job now uses Node 22, matching the docs
  toolchain's declared runtime and the already-current deploy/docs workflows.
  Production remains unchanged until a manual website deploy.
- **2026-07-29:** Added a same-origin `/changelog` that turns verified shipped
  milestones into concise, user-visible outcomes. The public footer now exposes
  Changelog, routes Roadmap to GitHub Issues, and links Source to the canonical
  repository. No app runtime, model, privacy, or deployment behavior changed.
- **2026-07-25:** Cancelled the unimplemented `durable-working-runtime`
  proposal. The existing companion-consolidation plan remains authoritative;
  any future background-work expansion starts from current product truth and
  requires a fresh bounded change.
- **v0.3.12–0.3.14 cycle:** Her-arc voice loop, trust surfaces, on-device model supply, macOS integrations, executor/planner v10, MCP/recipes, landing shipped.
- **2026-06-20:** Restraint policy, episodic memory, wake word, proactive nudges, barge-in VAD, demonstration replay, trust-and-failures, recipe library, planner tier picker, cloud-bridge toggle, chat interface, conversational thread memory, first-run experience, morning triage, inclusivity surface, always-listening mode, unified memory, local RAG layer (substrate), local VLM runtime port, WhisperKit streaming scaffold, HUD intent disambiguator, dictation postproc, v8/v9/v10 planner iterations, click executor improvements, set-of-mark click recovery, executor surface, Her-arc roadmap meta — all landed.
- **2026-07-04:** Quality overhaul — sprint payload reviewed + fixed (speculative fast-action double-execution, dead dual-agent prefetch removed, dictation trigger tightening); meeting-notes shipping bugs fixed (16 kHz sample-rate labeling, stop-time OOB crash, crash repair, O(1) memory, cross-track alignment, privacy-pinned synthesis); amber indicator extended to headless planner turns; release-from-main guard + hardware smoke checklist; premium chat panel phase 1 (flag-gated); landing meeting-notes wedge + /privacy + /terms; PRs #57–#63 landed. Teachable skills shipped — describe a `.skill.md` skill by voice or typed form, structured on-device by the privacy-pinned local planner (`docs/product/prds/teachable-skills.md`).
- **2026-07-06:** Adaptive meeting-note profiles shipped (meetily-informed, Pace-native; OpenSpec adopted as the fleet spec workflow — `openspec/changes/adaptive-meeting-notes`). Notes now shaped by a selectable `PaceMeetingNoteProfile` (bundled general/standup/one-on-one + user overrides), selection precedence explicit → default pref → optional local inference → general (`general` reproduces the legacy output byte-for-byte, default). Action items are transcript-grounded (`quote` → `PaceMeetingActionItemSource{timestamp, quote}`) with a panel jump-to-transcript control and grounding in the retrieval doc. Fully on-device. Rejected as non-fits from meetily: its 7 markdown-table templates, VAD (segmenter already covers it), RMS ducking (two-track is better), real-time transcription + diarization (separate large efforts).
- **2026-07-11:** Planned-backlog closeout — WhisperKit streaming bridge confirmed fully wired (was Planned #5); meeting-notes audio fast-follow shipped (v0.3.18/v0.3.19, was #6); meeting audio capture moved off the main actor to a per-track `AsyncStream` serial writer with FIFO guarantee (was #7, hardware smoke pending); bundled-MLX planner default decided to stay opt-in with drift copy aligned (was #8); speaking-time RAG prefetch deferred with rationale (was #9). Learning roadmap expanded to cover the whole project — `docs/knowledge/learnings/` now indexes 9 themed pages (60+ concepts, all "Why here" filled, DRY, cross-linked). Doc drift fixed: MCP bundled catalog is 4 servers (composio supersedes github/slack/linear), not six.
- **2026-07-12:** Distillation flywheel + Codex brain + cleanup. Pace-tuned turn collection flipped **default-ON** (local + redacted) and now collects cloud/Codex turns too, each **provenance-tagged** so commercial-model turns can be filtered before training (ToS-sensitive — the teacher-distillation strategy; PR #72). **Codex as a first-class general planner brain** shipped — new `.cliDirect` tier direct-spawns the `codex`/`claude` CLI for all turns under the full off-device contract (consent+soak, amber capsule, audit-log, fail-loud), OpenSpec `codex-general-brain` archived (PR #77; #71 superseded). Ruthless dead-code cleanup: **34 unused symbols removed** (Periphery 75→41, `scripts/find-dead-code.sh` fixed for beta Xcode; PR #75); planner-client message-building dedup (#73); crashRepair test fixed for macOS 27 (#74, caught via local build). Release 0.3.20 prepped (`docs/operations/release-notes/0.3.20.md` + notes-file wiring; PR #76) — awaiting the hardware smoke + signed build.
- **2026-07-12 (later):** Codex promoted to the primary **phone-a-friend** default, plus one unified RAM-aware provider UI. Research lane defaults to **Codex** for fresh installs (upstream `.claude`→`.codex`, model unset so Codex uses its own authenticated model; existing users' persisted upstream honored). Scheduled/cron fires route to a Codex direct-spawn brain **only when direct-spawn consent + 24h soak are satisfied** (`cronTaskBrainDecision`, sharing `cliDirectDispatchDecision`), else fall back to the local planner — a background fire never silently goes off-device. Settings → Models gained a **planner-brain picker** folded into the RAM budget section: PR #79's `PaceModelMemoryBudget` model + rich budget UI merged in, and picking a cloud/Apple-FM brain frees the local-planner RAM while the section live-updates the per-model breakdown, fits verdict, and largest-VLM-that-fits recommendation (shared `selectPlannerTierWithConsent`, no duplicated consent logic). **#79 superseded.** 1400/1400 tests.
- **2026-07-12 (history):** "See my past research and recurring tasks" shipped. New Settings → **Tasks** tab lists `PaceCronScheduler` recurring tasks (humanized interval, skips-weekend note, last-run relative time, delete); `PaceCronTask` gained a backward-compatible `lastRunAt`. New **`PaceResearchJournal`** (`researchHistory` source, mirrors the screen-watch journal) captures each research turn as `{question, answer}` via a strictly `isResearchTurn`-guarded, non-blocking, fire-once agent-loop hook (question = original transcript) — browsable in Settings → Memory → Past research and recallable. 1417/1417 tests (+17).
- **2026-07-12 (focus passes + web):** Honest quality assessment of drawing/skills/memory → two focus passes. **Skills (#84):** found + fixed a pre-existing bug where taught skills NEVER executed (run prompt re-matched the skill parser; now gated on `activeSkillRun`); `requiredPreferences` enforced at run time (recipes' store seam + wording); `toolCall` honored in the planner prompt (byte-identical without); `PaceSkillRunJournal` local JSONL run telemetry. 1430/1430 tests. **Grounding measurement (#85):** `eval-vlm-mark-reading.py` (119 synthetic Set-of-Mark cases, renderer-exact), `capture-grounding-corpus.sh`, `eval-vlm-grounding.py` (real-VLM fixture eval, >30pp AX-blind bar) — first numbers pending an LM Studio run. **Website (#86):** 15 per-competitor `/compared/<slug>` SEO pages from one shared component + sitemap.xml/robots.txt (no new deps); capability coverage completed (Features 7→10 verbs, Automation/Reach/Trust sections, JSON-LD featureList ×13) with a no-grounding-accuracy-claims guard. **CI (#82):** coverage opt-in + DerivedData cache — measured 36m11s→32m57s (~9%); step timings revealed the real cost is the ~30-min Test step (build is ~3 min), so the next CI lever is test parallelization, not build caching.
- **2026-07-12 (live gauntlet → drawing works):** Live end-to-end testing on real hardware (deeplink-driven, ground-truth-verified via thread-memory/traces/journals/screenshots — see `reference` memories) took the drawing pipeline from never-working to a **red circle visibly drawn on screen by voice command**. Fix chain, each layer a real bug: **VLM (measured):** default `ui-venus-1.5-2b` is torchSafetensors — LM Studio cannot load it (vision silently dead); `ui-venus-1.5-8b@4bit` = **84.9% mark-reading** (101/119, ~783ms) via the #85 suite — repo default decision pending. **Skills run by voice (#89):** flow parser's bare "run " prefix swallowed every skill-run utterance; + fuzzy slug resolution. **Planner (#90):** the failures were INSIDE the decode-constrained v10 envelope — `Draw.annotation` missing from the documented action vocabulary, `payload.calls` untyped, contradictory plan-act-observe prose; new `fm-fixtures-actions` family 2/8→8/8 (decoded-action scoring via `evals/pace_v10.py` mirrors), existing 19/19 kept, latency improved. **Overlay (#91):** mascot mode hid the window hosting the annotation layer — presence-callback transient reveal; + invalid-structured-JSON retry (cache_prompt off on retry, audited). **CI honest+fast (#88/#92):** Test step was `continue-on-error` + xcpretty-blind (never really gated!); mic-less-runner AVAudioEngine hang was the 30-min wedge; `macos-latest` lottery serves macOS 15 images that can't run macOS-26 tests; parallel workers crash (mass 0.000s failures) → pinned `macos-26`, serial, 3-iteration retry, zero-tests guard: **Test 30m34s → ~1-3 min, and green means green**. Learning docs +7 concepts (#93). Known follow-ups: few-shot coordinate echo; `PacePlannerModelResolver` silently swapping brains (served gemma-3-12b when qwen unloaded — needs fail-loud + served-model in traces); MCP fixture subprocess vs parallel test workers.
- **2026-07-13 (companion closeout):** Always-On Companion Mode gained a real opt-in AVFoundation/Vision camera source, user-taught object tracking, and a bundled local pre-STT Core ML wake path. `PaceWakeWordClassifier` uses exact labels `hey_pace` and `background`; missing or invalid assets fail closed before STT. Silent cards and spoken interventions are separately default-off and now flow through intervention/restraint policy; routine promotion requires three unique supporting observations. The owner explicitly directed "push through," accepting the remaining unmeasured live/hardware and manual Xcode `Cmd+R` risk. No hardware threshold or manual run is claimed as performed; the dogfood table remains a release follow-up.
- **Active plans:**
  - `docs/current/plans/autonomous-companion-consolidation.md` — canonical handoff for the remaining product-level gaps: persistent goal/activity understanding, shared proactive prioritization, outcome-driven learning, background-work UX, surface consolidation, and live proof through five acceptance stories.
  - `docs/current/plans/pace-tuned-model-v1.md` — collection now default-ON; LoRA pending accrued turn volume (filter by `plannerProvenance` before training a shippable model).
- **Test suite:** the last historical green count was ~1435 test cases via `scripts/test-pace.sh`; the current 2026-07-17 Xcode 27 beta baseline is compile-blocked as recorded under **Blocked** below. CI runs the full suite on every push/PR via `.github/workflows/ci.yml` — pinned `macos-26` runner (the `macos-latest` pool serves macOS 15 images that cannot run macOS-26-target tests), serial execution (parallel workers crash on the CI image), `-retry-tests-on-failure -test-iterations 3` for the timing-sensitive tail, a zero-tests-executed guard, and 3 hardware-bound tests gated behind `TEST_RUNNER_PACE_CI` (they still run locally). Coverage is opt-in via workflow_dispatch. Local isolated-DerivedData builds require the Metal Toolchain (`xcodebuild -downloadComponent MetalToolchain`) because `mlx-swift` compiles Metal shaders.

## Products

| Product | Surface | Role |
| --- | --- | --- |
| Pace macOS app | Menu-bar/notch capsule + floating panel | On-device voice agent with optional screen actions |
| Marketing site | `website/` on Cloudflare Pages | Try/Pace/Studio pricing, on-device pitch, FAQ |
| Pace-tuned model scaffold | Settings export + eval scripts | Local turn collection → LoRA training pipeline |
| MCP + automations | Command Center, bundled definitions, flows, skills, and Shortcuts | Local tool bridge plus one reusable-work catalog |

## Features (shipped)

### Voice loop & core UX (v0.3.12–13, Her-arc)

- Push-to-talk with a hardware-derived Living Notch signal; Codex-style cursor with gradient arrow.
- Streaming sentence TTS for sub-500 ms perceived latency; TTFSW logged per turn (`scripts/benchmark_ttfsw.sh`).
- In-window chat (`cmd+shift+P`) in menu-bar panel.
- Intent classifier routes chitchat / pure-knowledge / screen-action paths.
- VLM-skip heuristic for non-screen-referential transcripts; override `AlwaysRunLocalVLMRegardlessOfTranscript`.
- Speculative planner race (first step): Apple FM lite vs full VLM path; action parsing always from full planner text.

### Automations and reusable work

- One typed catalog covers bundled deterministic automations, recorded flows,
  installed macOS Shortcuts, teachable prose skills, and validated Pace
  Programs.
- Natural transcripts resolve exact authored triggers without a model, then use
  the privacy-pinned local intent resolver only for genuinely semantic matches.
- “Create an automation” and “teach a skill” share one local authoring pipeline:
  fixed typed automation first, validated Pace Program second, prose skill as
  the flexible fallback.

### Trust & failures

- 5-second floating undo banner for reversible mutations; `Undo.last` via executor.
- 30-second reply replay after TTS (same post-processed string, no re-plan).
- `PaceFailureNarrator` — deterministic plain-language failures (planner offline, permission, click missed, TTS sidecar, MCP).
- `PaceRestraintGate` — silence during active calls; proactive cooldown.
- Privacy dashboard reads local `PaceAPIAuditLog` JSONL only.

### Restraint policy & proactive (opt-in, default OFF)

- Wake word (ANE), proactive nudges, barge-in VAD, demonstration replay — gated by restraint.
- Posture watch (frames never stored), focus-fatigue nudges, calendar pre-meeting nudges.
- Morning brief (`PaceMorningTriageScheduler`) parked on panel when restraint says quiet.
- Watch mode: `PaceScreenWatchModeController` + voice commands via `PaceWatchModeCommandParser`.

### Always-On Companion Mode (opt-in, default OFF)

- Typed provenance-bearing world observations, bounded local persistence, exact last-seen/change/presence queries, correction, decay, clearing, and conservative three-support routine promotion.
- Separately consented low-rate camera, taught-object, screen, Mac-context, and bundled pre-STT Core ML wake sources; people remain non-identifying and raw frames/pre-wake audio are never persisted.
- Silent cards and spoken interventions are independent default-off opt-ins. Cards retain provenance; speech re-checks active-call, Focus, input, expiry, and cooldown restraint before delivery.
- OpenSpec `always-on-companion-mode` archived on 2026-07-13 at 40/40 tasks. Hardware thresholds and manual Xcode checks remain explicitly unmeasured release evidence under the owner's milestone risk acceptance.
- PacePad Companion V1 is implemented in source as a second target: authenticated
  LAN pairing/reconnect, an always-awake full-screen deep-blue CRT face with
  hidden system chrome, auto-hiding controls, low-energy/pixel-shift idle
  protection, tap-to-talk and tap-to-interrupt, actionable recovery, iPad
  speech, semantic local presence, requested-only stills, and privacy/night
  controls reuse the Mac conversation and proactivity pipelines. Physical-iPad permission,
  reconnect, thermal, 12-hour, and 14-day dogfood gates remain open; this is not
  a release or shipped-hardware claim.

### Memory & recall

- Two-tier thread memory: last 4 turns verbatim + rolling Apple FM summary; persists `~/Library/Application Support/Pace/thread-memory.json`.
- Episodic memory for durable facts (separate from thread summary).
- Screen-watch journal + app-usage journal (7 days, NSWorkspace — no extra permission).
- Research-history journal (`PaceResearchJournal`, `researchHistory` source): each research turn captured as `{question, answer}`, browsable in Settings → Memory → Past research and recallable ("what did I research about X?"); 30-day/100-entry retention.
- CoreSpotlight memory mirror; memory write-time enrichment.

### On-device model supply

- In-process MLX planner (Qwen3-4B), MLXVLM, chained embedder (MLX + Apple NL fallback).
- Qwen3 TTS via TTSKit; WhisperKit auto-default ASR path scaffolded.
- Settings → Models tab: download prefetch, Info.plist model manifest for Sparkle delivery.
- RAM-aware budget section (`PaceModelMemoryBudget`): per-model resident-RAM estimate registry, fits/over-budget verdict, and `largestVLMThatFits`. Folds in a **planner-brain picker** — selecting a cloud/Apple-FM brain frees local-planner RAM and the budget + biggest-fitting-VLM recommendation update live.
- Eval-gate harness pins shipping model identifiers (`PaceBundledModelsSettingsTests.shippingDefaults`).

### macOS integrations

- App Intents — Siri / Shortcuts / Spotlight entry points.
- `pace://` deeplinks: `listen`, `chat?text=`, `watch?enabled=`, `panel` — reject-on-ambiguity parser.
- NSDataDetector entities; IDE focus detector; thermal-state advisor.
- Focus Status in restraint gate; long-form audio transcription.
- Contacts resolution for Mail compose; EventKit calendar/reminders; Finder/Notes/Mail/Things/Shortcuts/Messages integrations.

### Executor & planner (v0.3.14)

- **Click executor:** top-K parser/scorer, focused-window scoring, AX verify/retry, recency hints, unit fixtures.
- **FastPath observation v1:** lightweight bounded AX polling replaces fixed
  click-verification and agent-loop settling waits, returning early on visible
  state change while preserving legacy maximum waits and full-tree timeout
  verification.
- **Set-of-mark click recovery:** Phase A miss-case (`PaceSetOfMarkClickRecovery`).
- **Planner v10 + executor surface:** typed envelope, registry validation, streaming fields, smoke runners.
- **Click ambiguity fixtures**, v10 generic field streaming, executor smoke runner, remote model manifest, v10 eval gate.
- Grammar-constrained model gate remains TinyGPT/eval gated — not runtime default.
- Tool registry (`PaceToolRegistry`) validates at startup; grouped parallel `<tool_calls>` JSON + legacy action tags.

### MCP & recipes

- Persistent official Swift MCP SDK stdio sessions with fixture integration tests, per-server serialization, real connection tests, and actual tool schemas.
- Bundled catalog — 7 optional servers (Playwright, Peekaboo, filesystem, fetch, AppleScript, Linear read only, Composio), installed atomically into `mcp-servers.json`. Linear uses its official read-only OAuth endpoint through pinned mcp-remote; Composio remains optional.
- Recipe library: 5 bundled flows (morning-standup, weekly-review, email-zero, focus-mode, end-of-day); voice install/uninstall.

### Automations, programs, flows, skills, and tools

Five complementary "do more than talk" layers, from most literal to most flexible:
- **Tools** (`PaceToolRegistry`) — atomic built-in capabilities (click, type, open app…).
- **Automations** (`PaceAutomationCatalog`) — bundled and Shortcuts-backed typed action sequences, semantically resolved from ordinary requests and run through the fast local action path.
- **Programs** (`PaceProgramDefinition`) — user-taught condition/repetition graphs and isolated JavaScript Powers that compile into the same validated typed actions. “Add a Power” uses the selected consented authoring planner; saved code runs locally without rebuilding. The SDK supports speech, local media, animated SVG and native interactive teaching cards. It does not expose shell, files, network or arbitrary UI callbacks. Runtime and card contracts: [systems](docs/architecture/systems.md).
- **Flows** (`record_flow`) — user-recorded AX steps, replayed **verbatim** (pixel tier).
- **Skills** (`.skill.md`) — natural-language step lists the planner **re-grounds each run** (intent tier). **Teachable by telling** (PRD `docs/product/prds/teachable-skills.md`): say "teach a skill …" to use the selected, consented planner, or enter the steps directly in Settings → Powers → "Teach a power". Taught powers are saved to `~/Library/Application Support/Pace/skills/` and can be run with "run power <name>".

### Planner tier picker & optional cloud paths

- Settings → Planner: Local (default) / Apple Foundation Models / CLI bridge / Direct API BYO-key (Keychain) / CLI direct (Codex/Claude direct-spawn). Also selectable from the Settings → Models RAM-budget brain picker via the shared `selectPlannerTierWithConsent`.
- Direct API keys never in UserDefaults/logs; off-device turn amber indicator.
- Cloud bridge consent + 24-hour soak gate; fails loud unless explicit fallback toggle.
- **Codex is the phone-a-friend default:** research lane defaults to Codex (fresh installs), and cron/scheduled fires use Codex when direct-spawn consent + soak are satisfied, else the local planner — background fires never silently go off-device.

### Landing & product scaffold

- Astro landing deployed to Cloudflare Pages (`pace` project).
- Sections: Nav, Hero (CSS demo), OnDevice, Features, Comparison, Pricing, FAQ, Footer ("0 bytes" counter).
- OG PNG at `website/public/og-image.png`; regenerate via `scripts/generate-og-image.sh`.
- Social proof section is live (`showSocialProofSection = true`) showing 3 **anonymized theme cards** (no fictional names, per the fleet landing standard); a flag-gated dummy attributed layout (`showDummyAttributedTestimonials`, default OFF) exists for local preview only. Real attributed quotes pending permission.
- Commerce config: `src/config/commerce.ts` — mailto checkout fallback.

### Pace-tuned model scaffold

- Settings opt-in exporter → `~/Library/Application Support/Pace/pace-tuned-turns.jsonl` (redacted).
- `scripts/export-pace-tuned-turns.sh` → `evals/pace-tuned-export/`.
- `scripts/train-pace-tuned-model.sh` + eval gate docs in `docs/current/plans/pace-tuned-model-v1.md`.
- Holdout fixtures: `evals/fm-fixtures-holdout/` never used for training.

### Eval & quality

- FM fixture sets: v1, v2, holdout, OOS, destructive, ambig — under `evals/fm-fixtures*/`.
- VLM fixtures: `evals/fm-vlm-fixtures-v1/` for vision-grounded planner cases.
- `scripts/eval-planners.py` — empirical planner comparison (Qwen3-30B-A3B baseline).
- `scripts/eval-v10-gate.sh` — grammar-constrained gate for shipping decisions (`PACE_RUN_MLX_EVAL=1` for MLX path).
- `scripts/benchmark_ttfsw.sh` — aggregates TTFSW/TTFT from app logs for publishable latency tables.
- Live-app executor smokes: `scripts/smoke-executor-surface.sh` (manual-only, not CI).
- Coverage spans: action tag parser, click ambiguity fixtures, set-of-mark recovery, MLX planner eval harness, MCP catalog/installer, restraint gate, annotation overlay, remote model manifest, streaming field detector, privacy dashboard classification, IDE focus detector, thermal advisor, Spotlight indexer, CompanionManager extension modules.

### Settings & configuration surfaces

- **Pace Command Center** (gear from notch panel or Open Pace): one resizable
  window with searchable Work, Observe, Configure, and Diagnostics groups.
  `PaceSettingsWindowManager` is a compatibility router into this window, not a
  second host. It preserves MCP, permissions, voice, preferences, memory,
  tasks, action history, planner, models, flows, and privacy surfaces.
- **Info.plist switches** documented in `docs/development/info-plist-switches.md` — `EnableActions`, `UseLocalVLMForScreenContext`, `TranscriptionProvider`, `TTSProvider`, planner/VLM URLs, smoke hooks (`PACE_ENABLE_SMOKE_HOOKS=1`).
- **First-run default:** fresh installs with no planner tier UserDefaults prefer Apple Foundation Models when Apple Intelligence available; existing users unchanged.

### Action & tool surface (agent mode)

- Grouped parallel `<tool_calls>` JSON with sequential outer array; legacy tags still parsed.
- Local tools: click/double-click, type, key chords, scroll, open app/URL, music/volume/brightness, calendar/reminders, mail compose, Notes/Things/Shortcuts/Messages, clipboard read, window snap, `download_file` (http(s) → ~/Downloads, approval-gated), `run_flow` / `record_flow`, MCP passthrough.
- AX-first targeting (`PaceAXTargeter`) with CGEvent fallback; session mutation log + undo for set-value edits.
- Approval policy: risky/non-undoable actions prompt when `Approve Risky Actions` on; routine local actions execute without popup.

### Website (`website/`)

- Astro 5 static export; Cloudflare Pages project **`pace`**.
- One public-surface registry drives the 27-route sitemap, compact agent
  catalog, and generated Markdown alternates; the docs build owns its own
  Markdown corpus and machine-readable index.
- Five evidence-first field guides explain the product's local architecture,
  permissions, network exceptions, actions, and meeting-note boundaries.
- Components: Nav, Hero (CSS-only animated demo), OnDevice pitch, Features (six capabilities), Comparison vs Wispr/Raycast/MacWhisper/Siri, Pricing (Try/Pace/Studio), gated SocialProof, FAQ (eight questions), Footer with "0 bytes" counter + founder signature.
- Commerce: `src/config/commerce.ts` — mailto fallback; `PUBLIC_PACE_CHECKOUT_URL` / `PUBLIC_STUDIO_CHECKOUT_URL` at deploy.
- OG: `public/og-image.png` via `scripts/generate-og-image.sh`; audit against `fleet/LANDING_STANDARD.md`.

## Work queue

Open work is tracked only in [GitHub Issues](https://github.com/HeyPace/pace/issues).
An open issue is a to-do, a linked pull request is in progress, and merge plus
issue closure makes the work done.
