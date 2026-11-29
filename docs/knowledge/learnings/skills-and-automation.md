# Skills and automation

Pace automates repeated work through distinct execution modes. **Typed local
automations** compile fixed tool calls; **Pace Programs** add bounded local
branching and repetition; **recorded flows** replay literal demonstrations;
**skills** ask the selected planner to re-ground natural-language steps; and
**Shortcuts** execute opaque workflows owned by macOS. The unified read-only
catalog labels those modes instead of flattening them into one claim.

## Deterministic local automation providers
- What: Bundled manifests under `Resources/automations/` name canonical Pace tools and bounded JSON arguments. `PaceAutomationCompiler` serializes those calls into the existing parser dialect and refuses partial parses, so execution reuses normal preflight, approval, executor, observation, and audit behavior without invoking a planner.
- Catalog: `PaceAutomationCatalog` discovers typed manifests, Pace Programs, saved flows, skills, and installed Shortcuts. “List my automations” shows execution modes. “Run automation &lt;name&gt;” resolves an exact name. Ordinary requests can execute a unique exact authored alias.
- Shortcuts: `PaceShortcutsAutomationProvider` queries `/usr/bin/shortcuts`, caches only successful catalogs for five minutes, and supports explicit source-specific list/run commands.
- Privacy: Catalog names and listing responses are not added to planner prompts or conversation memory. Only running a planner-grounded skill enters that skill's existing execution path.
- Where: `PaceAutomationDefinition.swift`, `PaceAutomationCatalog.swift`, `PaceAutomationIntentResolver.swift`, `PaceShortcutsAutomationProvider.swift`, and pre-planner dispatch in `CompanionManager+AgentLoop.swift`.

## Resolving a Power name

- What: The chat catalog and voice recovery both resolve a selection against the current inventory before dispatch. An unclear spoken run request can suggest a close Power name and wait for confirmation. Cancellation, expiry, or a changed saved definition can prevent dispatch.
- Why here: The name retrieved from a transcript is evidence about intent. Only an exact authorized match or the user's confirmed selection can run the saved operation. Ordinary paraphrases without an exact authored alias continue through the selected planner.
- Where: `PaceChatPowerCatalog.swift`, `PaceSpokenPowerRecovery.swift`, `CompanionManager+SpokenPowerRecovery.swift`, and `PaceManagedPowerStore.swift`. `PaceAutomationNaturalLanguageMatcher` labels exact and similarity-based evidence separately.

## Natural-language creation
- What: “create an automation …” and “teach a skill …” use the same least-powerful-complete ladder. The selected, consented planner first proposes fixed allowlisted calls, then a bounded Pace Program, then a planner-grounded skill. Each structured result is untrusted until its representation-specific validator accepts it.
- Pace Programs: The version-1 graph supports typed action steps, weekday/hour/frontmost-app conditions over one pre-run snapshot, and literal repetition. It requires real conditional/repeat logic, validates every inactive branch, and caps depth at 4, source nodes at 50, repeats at 10, and worst-case action steps at 50. It compiles into the existing typed executor and never calls a model during a run.
- Authority boundary: A version-1 program is an inert graph of typed action requests. The separate JavaScript Power path runs in an isolated XPC worker with time and output limits. The host validates its returned actions and media references before they enter the usual approval and execution pipeline. See `PaceJavaScriptPowerRuntime.swift` and `CompanionManager+Powers.swift`.
- Storage: User typed definitions live under `~/Library/Application Support/Pace/automations/`; programs live under `~/Library/Application Support/Pace/programs/`; prose skills remain separate. Atomic writes refuse cross-catalog normalized-name and identifier collisions, and invalid files are skipped independently.
- Where: `PaceProgrammableSkill.swift` owns the program model, strict decoder, validator, context evaluator, compiler, store, and authoring contract. `CompanionManager+AgentLoop.swift` owns the shared authoring calls; `CompanionManager+LocalMemoryCommands.swift` owns discovery and model-free dispatch.

## Teachable skills (`.skill.md`)
- What: A skill is a numbered step list stored as a `.skill.md` file (YAML frontmatter + `## Steps` body) that the planner **re-grounds every run** rather than replaying recorded UI actions.
- Why here: The most flexible automation tier — resilient to UI changes because each run re-interprets the steps against the current screen, unlike a recorded flow's verbatim role-path replay.
- Where: `PaceSkillLoader.swift` — `PaceSkillFile` (parsed model: `name`, `slug`, `description`, `category`, `requiredPreferences`, `trigger`, `steps: [PaceSkillStep]`, `notes`); `PaceSkillLoader.parse`/`serialize` round-trip the format; `toPlannerPrompt` turns steps into a numbered instruction prompt for the agent loop.
- Source: internal — `.skill.md` format compatible with common agent skill files (see file header comment).

## Teaching a skill by voice or form
- What: Completed teach/create transcripts can become a typed automation, Pace Program, or prose `PaceSkillFile`; typed chat and finalized voice share that transcript seam. The Settings form remains a deterministic manual editor for planner-grounded prose steps.
- Why here: “Teachable by telling” describes the product surface, not one storage format. Fixed work should not pay a model on every run, bounded logic should remain deterministic, and only genuinely contextual work should use a planner-grounded skill.
- Where: `PaceProgrammableSkill.swift` and the shared reusable-work handler in `CompanionManager+AgentLoop.swift`; prose persistence remains in `PaceSkillLoader.save`/`deleteUserSkill`/`listUserSkills`.
- Source: internal — no external spec.

## Skill command parser
- What: A pure, deterministic parser that recognizes "teach a skill…", "list skills", "install/run the `<name>` skill" before the transcript ever reaches the planner.
- Why here: Fast-path routing — teaching, installing, and running a skill are all one-shot deterministic intents that would otherwise burn a planner round-trip; the create-phrase check runs first so "teach a skill that lists my tasks" doesn't get misrouted to the list branch.
- Where: `PaceAutomationCommandParser.swift` — `PaceSkillCommand` (enum: `.list`, `.run`, `.install`, `.create(rawDescription:)`), `PaceSkillCommandParser.parse`.
- Source: internal — no external spec.

## Recorded flows (pixel tier)
- What: A flow records a literal sequence of AX-tree clicks/keystrokes during a user demonstration (`PaceAXRolePath` per step), then replays them verbatim by walking the same recorded accessibility role-paths, with adaptive retry (delay grows ×1.5, capped, per the file header) if a step's target hasn't resolved yet.
- Why here: The least flexible but most literal automation tier — exact reproduction of a demonstrated sequence, used when a skill's re-grounded interpretation would be too loose (e.g. a precise multi-field form fill).
- Where: `PaceFlowReplayer.swift` — `PaceFlowReplayer` (replay engine), `PaceFlowReplayOutcome`, `PaceAXPressResolution`, `PaceLiveFlowReplayActionSink`; recording side in `PaceFlowRecorder.swift` — `PaceFlowRecorder`, `PaceAXRolePath`; the stored model, `PaceRecordedFlow`, lives in `PaceFlowReplay.swift`.
- Source: internal — no external spec.

## Flow store
- What: Atomic JSON persistence for recorded flows — one file per flow, keyed by a slug derived from the flow's display name.
- Why here: Recorded demonstrations retain literal replay semantics and stay separate from bundled typed automations.
- Where: `PaceFlowStore.swift` — `PaceFlowStore` (`slug(for:)`, atomic `writeAtomically`), `PaceFlowStoreError`; the Settings surface for browsing/deleting flows is `PaceFlowsSettingsTab.swift`.
- Source: internal — no external spec.

## Bundled typed automations
- What: Seventeen honest, model-free starter workflows ship across Notes templates, local Calendar reads, standard focus/break timers, Finder locations, current-window layouts, bounded media control, weekly review, and end-of-day reset.
- Why here: Native Notes and EventKit actions express the complete outcome more reliably than recorded keystrokes. Every manifest is versioned, registry-validated, allowlisted, and compiled completely at startup.
- Where: `Resources/automations/<identifier>.json`, loaded and validated by `PaceAutomationDefinitionLibrary`.
- Boundary: This library does not replace the other execution tiers. App-specific demonstrations remain flows, contextual procedures remain planner-grounded skills, user-owned OS workflows remain Shortcuts, and cron/background agents remain schedulers.
- Source: internal typed manifest contract.

## Voice command parsers (pre-planner fast path)
- What: A family of small, pure, deterministic parsers that each recognize one automation surface's trigger phrases and short-circuit before the transcript reaches the planner or intent classifier.
- Why here: Listing or selecting an automation, running an installed Shortcut, toggling watch mode, starting a profiled meeting, or teaching/running a skill should not burn a planner round-trip merely to choose a route.
- Where: `PaceAutomationCatalog.swift` — `PaceAutomationCatalogCommandParser`; `PaceWatchModeCommandParser.swift`; `PaceShortcutsAutomationProvider.swift`; and `PaceAutomationCommandParser.swift` for meeting, skill, cron, and background-agent commands.
- Source: internal — no external spec.

## Voice-command parser precedence (a chain, not independent parsers)
- What: The pre-planner routes are tried in a fixed sequence (`CompanionManager+AgentLoop.swift`: explicit automation → Shortcut → create automation/skill → conservative natural match → flow → remember-site → cron → background-agent → meeting-mode → skill), and an earlier route can match and short-circuit a phrase that was meant for a later one.
- Why here: `PaceFlowCommandParser`'s bare `"run "` / `"play back "` / `"do "` prefix match (`PaceFlowReplay.swift:128`) runs before `PaceSkillCommandParser`, and its `.run` case returns immediately — even on a miss ("i couldn't find a flow named X", `CompanionManager+DemonstrationFlow.swift:26-34`) — without falling through to try the skill parser next. A greedy bare prefix earlier in the chain can starve a more specific parser later in it; the fix is chain-level ordering/deferral discipline, not a fix to either parser in isolation. Regression-test the chain's dispatch order, not each parser alone.
- Where: dispatch order in `CompanionManager+AgentLoop.swift` (parser calls around lines 853-923); the starvable prefix match in `PaceFlowReplay.swift` (`PaceFlowCommandParser.parse`, line 128); the no-fallthrough `.run` handler in `CompanionManager+DemonstrationFlow.swift`.
- Source: internal — no external spec; general lesson (prefix-matching command chains need explicit ordering + deferral guards, not per-parser correctness alone).

## Meeting note profiles
- What: A selectable `PaceMeetingNoteProfile` (bundled `general`/`standup`/`one-on-one` in `Resources/meeting-note-profiles/`, plus user overrides) shapes how `PaceMeetingNotesBuilder` synthesizes a meeting's summary/action-items/decisions.
- Why here: Meetily-informed but Pace-native adaptive notes — the `general` profile reproduces the pre-profiles prompt byte-for-byte (the compat anchor), so adding profiles changed zero behavior for existing users by default.
- Where: `PaceMeetingNoteProfile.swift` — `PaceMeetingNoteProfile` (`.general` static value), `PaceMeetingNoteSection`; `PaceMeetingNoteProfileLibrary.swift` — `PaceMeetingNoteProfileLibrary.loadProfiles`/`resolveProfile`/`shouldInfer`. Selection precedence (`resolveProfile`): explicit per-meeting slug → non-`general` pinned default preference → locally-inferred slug (only when inference is enabled and no non-general default is pinned) → `general`.
- Source: internal — meetily-informed, no external spec.

## Cron scheduler
- What: A general-purpose recurring-task scheduler — "every 30 minutes check my calendar" — where each task is a stored interval + prompt that fires through the normal restraint-gated speaking pipeline.
- Why here: Extends automation from user-triggered reusable work to time-triggered tasks: a fired task sends its `taskPrompt` through the same planner pipeline a live voice turn would use, so scheduled automation gets the same tool/approval guarantees as a spoken command.
- Where: `PaceCronScheduler.swift` — `PaceCronScheduler` (`@MainActor` `ObservableObject`, `.shared`), `PaceCronTask`; voice grammar in `PaceAutomationCommandParser.swift` — `PaceCronCommandParser`/`PaceCronCommand`.
- Source: internal — no external spec.

## Consent-gated background automation

- What: Scheduled direct-CLI routing checks opt-in consent and waits 24 hours after the first direct-spawn use. Interactive foreground use can start on consent. If the scheduled CLI gate is unmet, the callback uses the pinned planner with the scheduler's background constraints.
- Why here: A scheduled task runs unattended. It rechecks the provider boundary when it fires.
- Where: `PaceCloudBridgeConsent.canRunScheduledDirectSpawnTurn`, `BuddyPlannerClientFactory.cronTaskBrainDecision`, and the scheduler callback in `CompanionManager+Lifecycle.swift`.

## See also
- [`README.md`](README.md)
