# Pace

Pace is a menu-bar assistant for Mac. Ask about the screen in front of you, point to a control, or give an app a task. You can choose a local planner or let Codex plan with the screen context you permit.

[Download for Mac](https://heypace.app/download) · [Product website](https://heypace.app/) · [Release notes](https://github.com/HeyPace/pace/releases/latest)

## Start with the public preview

**0.3.21** is the signed, notarized public download for Apple Silicon Macs running macOS 26 or later. Drag Pace into Applications, open it from the menu bar, and type a question such as “What does this message mean?” Turn on **Read My Screen** to include the current view. Enable actions and grant Accessibility access when you want Pace to operate an app.

Pace can open apps and Chrome profiles, use Peekaboo for desktop actions and Playwright for browser actions, do sourced research, record the screen, and take local meeting notes. It can also open Codex in Warp in a chosen project folder.

![Pace Command Center showing a saved workflow and available actions](website/src/assets/command-center-960.webp)

## What you can try in 0.3.21

| Try saying or typing | What happens |
| --- | --- |
| “Show me a rotatable 3D airplane.” | A labeled figure appears over the desktop. Drag to rotate it, select a part, or play a narrated lesson. Closing the figure stops its narration. |
| “Scroll down.” | Pace can scroll locally when the pointer is over the active window. A request naming a specific pane uses screen context. |
| “Show my to-do list.” | Pace requests Apple Reminders access and can list, create, reschedule, complete, or remove tasks. |
| “Add a Power called Greeting that plays thank-you-dance for four seconds and says thank you.” | Save the behavior and run it by name. Custom Powers can present local media, drawings, or interactive cards. You can update, disable, or remove them later. |
| “Resume my coding session and summarize the README.” | Give a retained Codex thread a new task in its workspace. Pace can report progress or cancel a session. |

Hold **Right Option** to speak after granting Microphone access, or type in the notch. Both inputs share one chat. You can reply in a thread, queue a request, stop the current turn, and browse actions under **Powers** in the chat header. Pace asks you to confirm a suggested match when a spoken Power name is unclear.

Start with typing while [physical microphone and hotkey verification](https://github.com/HeyPace/pace/issues/259) is pending. The [capability guide](docs/product/capabilities.md) covers example commands, setup, and limits. The [learning roadmap](docs/knowledge/learnings/README.md) follows those features into the source code.

## Privacy and providers

Speech recognition, local voices, conversation storage, and meeting-note synthesis can run on the Mac. With an external planner enabled, requests can include your prompt and permitted screen captures. An amber indicator marks off-device planning, and the local audit log records the request. External planners and integrations use their own accounts, limits, and pricing.

## Runtime architecture

- Typed chat and the AVAudioEngine transcription path enter the same dispatcher. A generation-based `PaceTurnLease` guards late work from cancelled turns.
- ScreenCaptureKit frames, Vision OCR, and Accessibility elements provide screen evidence. Structured `payload.calls` decode into typed actions that execute in source order after the applicable checks.
- JavaScript Powers run in an XPC worker that returns a bounded list of typed requests. Retained coding sessions use a separate Codex JSON-RPC transport with workspace-scoped approval.

[Source and test traces for 0.3.21](docs/knowledge/learnings/runtime-traces.md)
· [How Pace calls Codex and APIs](docs/knowledge/learnings/planner-transports.md)

## Fork Pace and try the agent lab

On an Apple Silicon Mac with macOS 26 or later, full Xcode and the Metal Toolchain, fork this repository and run these commands. Replace YOUR-ACCOUNT with your GitHub username.

```sh
git clone https://github.com/YOUR-ACCOUNT/pace.git
cd pace
bash scripts/run-fork.sh
```

The first build downloads Swift packages. This builds an ad-hoc signed copy in a temporary directory with public updates disabled. It does not replace an installed Pace. Copies share the same app identity and local data, so use a separate macOS account for an isolated profile. Ad-hoc builds may need fresh macOS permissions after rebuilding.

Open **Settings → Agent admin → Evals**, select **Run checks**, then move the stop time between the two actions. No planner account, microphone, screen access or paid signing certificate is needed for those exercises. See [Agent admin](docs/product/capabilities.md#agent-admin) for the measurement and learning controls.

## Build and test

Open the Xcode project on macOS, select the `leanring-buddy` scheme, and run it from Xcode. The repository provides isolated tests and a latency report for your own sessions.

```sh
open leanring-buddy.xcodeproj
bash scripts/test-pace.sh
bash scripts/benchmark_ttfsw.sh --last 10m
```

[Local setup](SETUP_LOCAL.md) · [Architecture](docs/architecture/overview.md) · [Test coverage](docs/development/test-coverage.md) · [Website development](website/README.md) · [MIT license](LICENSE)
