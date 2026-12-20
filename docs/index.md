---
title: Pace docs
description: Index of Pace documentation — the on-device macOS menu-bar voice agent.
---

## Pace documentation

On an Apple Silicon Mac running macOS 26 or later, [download the free Pace preview](https://heypace.app/download/)
and [try a typed request](https://heypace.app/download/#first-prompt).
Explore [what you can do in the public preview](product/capabilities.md).

This is the canonical documentation index for **Pace** — the on-device macOS
menu-bar voice agent. Markdown committed to this repository is the source of
truth. [Blume](https://github.com/HeyPace/pace/blob/main/blume.config.ts) renders it as a searchable site; it is the
presentation layer, not the truth.

Agent instructions live in the [repository AGENTS.md](https://github.com/HeyPace/pace/blob/main/AGENTS.md) (concise bootloader).
See [PROJECT_STATUS.md](https://github.com/HeyPace/pace/blob/main/PROJECT_STATUS.md)
for release availability and project history.

## Architecture

How Pace is built and why.

- [Pace runtime traces](knowledge/learnings/runtime-traces.md) — release-pinned
  call paths, wire formats, concurrency invariants, and Swift test suites.
- [How Pace calls Codex and APIs](knowledge/learnings/planner-transports.md) —
  process arguments, HTTP payloads, streaming events, and failure routing.
- [`architecture/how-it-works.md`](architecture/how-it-works.md) — learning-tier
  end-to-end walkthrough of one interaction (wake word → capture → retrieval /
  memory → plan → response) with a flow diagram. Start here if you're new to the
  system.
- [`architecture/overview.md`](architecture/overview.md) — doctrine (tinygpt's
  role, "steal from anywhere that runs local", the 100 ms / 500 ms latency
  budget, all-data-local) and the high-level constellation diagram.
- [`architecture/systems.md`](architecture/systems.md) — the per-system
  reference: planner tiers, STT/TTS/VLM, memory, actions, tools, MCP, watch
  mode, journals, proactivity, meeting notes, deeplinks, the plan-act-observe
  loop, and the speculative planner race. This is the canonical detailed
  architecture narrative.
- [`architecture/computer-use-runtime.md`](architecture/computer-use-runtime.md) —
  Pace FastPath: the native, semantic, state-synchronized action runtime; the
  technical edge it creates, the shipped substrate, and the path to complete it.
- [Architecture Decision Records](https://github.com/HeyPace/pace/blob/main/docs/architecture/decisions/0001-meeting-audio-capture.md) — Architecture Decision
  Records (ADRs), numbered `NNNN-slug.md`.
  - [`0001-meeting-audio-capture.md`](https://github.com/HeyPace/pace/blob/main/docs/architecture/decisions/0001-meeting-audio-capture.md) —
    in-process SCStream for two-track meeting capture (vs out-of-process
    CoreAudio tap).

- [Open-source credits](development/open-source.md) — pinned dependencies, optional helpers, and license notices.

## Product

What Pace does and where it's going.

- [`product/capabilities.md`](product/capabilities.md) — the tool catalog and
  capability classes ("what can I ask it").
- [`product/conversation-model.md`](product/conversation-model.md) — the
  two-tier in-context memory mental model (verbatim window + rolling summary).
- [`product/roadmap.md`](product/roadmap.md) — local roadmap and priorities.
- [Product briefs](product/prds/README.md) — product briefs:
  - [`ipad-companion-mode.md`](product/prds/ipad-companion-mode.md) — a
    persistent iPad face/camera/audio surface with the Mac as Pace's only brain.
  - [`on-device-meeting-notes.md`](product/prds/on-device-meeting-notes.md) —
    two-track capture → segmentation → on-device transcription → structured
    notes. Wedge against Granola/Otter/Fireflies.
  - [`premium-chat-panel.md`](product/prds/premium-chat-panel.md) —
    Claude-Desktop-style primary chat surface (phase 1 shipped, phase 2
    deferred).
  - [`teachable-skills.md`](product/prds/teachable-skills.md) — teach a
    `.skill.md` skill by describing it; structured on-device.
- [`product/companion-mode-privacy.md`](product/companion-mode-privacy.md) —
  Always-On Companion Mode data boundaries and indicators.
- [`product/companion-mode-dogfood.md`](product/companion-mode-dogfood.md) —
  the live/hardware dogfood gate for Companion Mode.
- [`product/pace-wake-word-classifier.md`](product/pace-wake-word-classifier.md) —
  the bundled Core ML wake model's runtime contract.
- [Brand assets](product/brand/README.md) — mascot SVGs and brand assets.

## Development

Building, testing, and navigating the codebase.

- [`development/key-files.md`](development/key-files.md) — per-file reference
  table (every source file, script, and bundled resource with purpose + line
  count). The canonical map of the codebase.
- [`development/info-plist-switches.md`](development/info-plist-switches.md) —
  every Info.plist switch that gates local VLM / planner / TTS-sidecar /
  transcription behavior, with defaults.
- [`development/test-coverage.md`](development/test-coverage.md) — EXEMPLARY
  coverage tier goals, per-component targets, local extraction, CI enforcement.
- [SETUP_LOCAL.md](https://github.com/HeyPace/pace/blob/main/SETUP_LOCAL.md) — full local-mode setup recipe
  (LM Studio, models, permissions).

## Operations

Releasing and running Pace.

- [`operations/release-smoke-checklist.md`](operations/release-smoke-checklist.md) —
  the hardware smoke checklist walked before every release. The unit suite is
  blind to hardware-boundary defects; this catches what it can't.
- [Operational runbooks](operations/runbooks/voice-mail-latency-demo.md) — operational runbooks:
  - [`voice-mail-latency-demo.md`](operations/runbooks/voice-mail-latency-demo.md) —
    reproducible `<700 ms` voice→Mail TTFSW measurement runbook.
- [Release notes](https://github.com/HeyPace/pace/tree/main/docs/operations/release-notes) — per-release notes.
  - [Pace 0.3.21 public preview](release-notes/0.3.21.md)
  - [`0.3.20.md`](https://github.com/HeyPace/pace/blob/main/docs/operations/release-notes/0.3.20.md)

## Knowledge

Durable learnings and competitive context.

- [Agent Lab](knowledge/learnings/agent-lab.md) — offline experiments in latency, permissions, cancellation and evaluation.
- [Learning roadmap](knowledge/learnings/README.md) — run a small task, then
  trace the code behind voice, Powers, diagrams, coding sessions, and meeting notes.
- [Competitive snapshots](knowledge/competitive/steal-catalog.md) — competitive snapshots
  and the steal-catalog (ideas to adopt, with the constraint "runs local").
  - [`steal-catalog.md`](knowledge/competitive/steal-catalog.md)
  - [`littlebird.md`](knowledge/competitive/littlebird.md)
  - [`dayflow-work-journal-snapshot.md`](knowledge/competitive/dayflow-work-journal-snapshot.md)
  - [`local-voice-assistant-snapshot.md`](knowledge/competitive/local-voice-assistant-snapshot.md)
  - [`project-minimi-rag-snapshot.md`](knowledge/competitive/project-minimi-rag-snapshot.md)
- [`knowledge/failed-approaches.md`](knowledge/failed-approaches.md) —
  approaches that were tried and rejected or deferred, with the reason. Read
  this before retrying a dead end.

## Current

The active cycle: objective, plans, and recommendation context.

- [PROJECT_STATUS.md](https://github.com/HeyPace/pace/blob/main/PROJECT_STATUS.md) — the full durable status
  record (timeline, shipped features, deferred/blocked, dependencies).
- [`current/PROJECT_RECOMMENDATION_CONTEXT.md`](current/PROJECT_RECOMMENDATION_CONTEXT.md) —
  fleet-wide product context for Starboard recommendations.
- [Active plans](current/plans/autonomous-companion-consolidation.md) — active plans:
  - [`autonomous-companion-consolidation.md`](current/plans/autonomous-companion-consolidation.md) —
    the canonical handoff for the remaining companion integration gaps and five
    acceptance stories.
  - [`pace-tuned-model-v1.md`](current/plans/pace-tuned-model-v1.md) —
    pace-tuned turn collection → LoRA training pipeline.

## Archive

Point-in-time snapshots preserved for history (not maintained).

- [Archive snapshot](archive/local-project-state-2026-06-02.md) — dated local-project-state and smoke-test snapshots.
  Prefer `PROJECT_STATUS.md` for current state.

## Adjacent surfaces (not under `docs/`)

- [OpenSpec specs](https://github.com/HeyPace/pace/tree/main/openspec) — OpenSpec specs and archived changes
  (spec-driven workflow). Specs: `ambient-perception`, `codex-direct-brain`,
  `companion-memory-policy`, `companion-mode-controls`, `meeting-note-profiles`,
  `proactive-companion-policy`, `temporal-world-model`,
  `transcript-grounded-actions`.
- [Eval fixtures](https://github.com/HeyPace/pace/tree/main/evals) — eval fixtures and harnesses.
- [Build and smoke scripts](https://github.com/HeyPace/pace/tree/main/scripts) — build/release/eval/smoke scripts.
- [Astro marketing site](https://github.com/HeyPace/pace/tree/main/website) — Cloudflare Pages surface.
- [SETUP_LOCAL.md](https://github.com/HeyPace/pace/blob/main/SETUP_LOCAL.md) — local-mode setup.
