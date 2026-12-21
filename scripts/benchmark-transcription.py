#!/usr/bin/env python3
"""Replay synthetic English commands locally. Requires macOS say and the Pace WhisperKit model."""

import math
import os
from pathlib import Path
import re
import statistics
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
LOG = Path("/tmp/pace-test-derived-data/last-build.log")
# Voice, added silence (ms), saved Powers enabled, reference text.
CASES = [
    ("Samantha", 0, 0, "Open Hacker News"),
    ("Daniel", 0, 0, "Can you please open GitHub and show me my latest pull requests"),
    ("Rishi", 0, 0, "Open Hacker News"),
    ("Samantha", 0, 0, "Can you please open GitHub and show me my latest pull requests"),
    ("Daniel", 0, 0, "Open Hacker News"),
    ("Rishi", 0, 0, "Can you please open GitHub and show me my latest pull requests"),
    ("Daniel", 0, 1, "Run Bouncing Ball"),
    ("Samantha", 0, 1, "Open Calendar"),
    ("Rishi", 0, 1, "Don't send the message"),
    ("Daniel", 0, 1, "Show me my reminders"),
    ("Samantha", 0, 1, "Take a screenshot"),
    ("Rishi", 0, 1, "What time is it"),
    ("Daniel", 0, 1, "Next command"),
    ("Samantha", 0, 1, "Run Morning Brief"),
    ("Rishi", 0, 1, "Open Finder"),
    ("Karen", 0, 1, "Schedule a reminder for Friday"),
    ("Tessa", 180, 1, "Don't delete the file"),
    ("Moira", 460, 1, "Search for train tickets"),
    ("Karen", 850, 1, "Cancel the last request"),
    ("Tessa", 1200, 1, "What's on my calendar"),
    ("Moira", 300, 1, "Please close the window"),
    ("Karen", 180, 1, "Remind me in ten minutes"),
    ("Tessa", 460, 1, "Never send that email"),
    ("Moira", 850, 1, "Pause the music"),
    ("Karen", 1200, 1, "Where is my download"),
    ("Tessa", 300, 1, "Turn down the volume"),
    ("Moira", 0, 1, "Open my shopping list"),
    ("Karen", 460, 1, "Transcribe this sentence"),
    ("Tessa", 850, 1, "Check the weather tomorrow"),
    ("Moira", 1200, 1, "Summarize the meeting notes"),
    ("Karen", 300, 1, "Find the nearest coffee shop"),
    ("Tessa", 0, 1, "Read the selected text"),
    ("Moira", 180, 1, "Show today's tasks"),
]


def words(text):
    return re.findall("[a-z0-9']+", text.lower().replace("’", "'"))


def stable_prefix(rows, target, count):
    # Count only correct drafts whose prefix survives all revisions and the final pass.
    since = None
    for kind, elapsed, transcript in reversed(rows):
        if transcript[:count] != target[:count]:
            break
        if kind == "draft":
            since = elapsed
    return since


def summarize(lines):
    events = [[] for _ in CASES]
    for line in lines:
        if line.startswith("PACE_REPLAY|"):
            _, index, kind, elapsed, text = line.split("|", 4)
            events[int(index)].append((kind, int(elapsed), words(text)))
    stable, second, release = [], [], []
    wrong_first = misses = wrong_final = ready = final_only = 0
    print("case  first stable release  first and final differences")
    for index, ((voice, delay, _, reference), rows) in enumerate(zip(CASES, events)):
        if not rows or rows[-1][0] != "final" or any(row[0] != "draft" for row in rows[:-1]):
            raise ValueError(f"Missing or out-of-order replay for case {index}")
        target = words(reference)
        release.append(rows[-1][1])
        wrong_final += rows[-1][2] != target
        ready += len(rows) > 1 and rows[-2][2] == target and rows[-1][2] == target
        final_only += len(rows) == 1
        incorrect_draft = len(rows) > 1 and rows[0][2][:1] != target[:1]
        wrong_first += incorrect_draft
        since = stable_prefix(rows, target, 1)
        pair = stable_prefix(rows, target, 2)
        if pair is not None:
            second.append(pair)
        if since is None:
            misses += 1
        else:
            stable.append(since)
        first = rows[0][1] if len(rows) > 1 else "-"
        print(f"{index:4} {first:6} {str(since):>6} {release[-1]:7}  {voice} +{delay}ms",
              rows[0][2][:1] if incorrect_draft else "",
              " ".join(rows[-1][2]) if rows[-1][2] != target else "")
    print(f"{len(CASES)} clips, {final_only} final only, {wrong_first} wrong first, {misses} no stable first word before final,"
          f" {wrong_final} wrong final")
    print(f"{ready}/{len(CASES)} complete correct drafts retained through finalization")
    for label, values in [("Stable first word", stable), ("Stable two words", second), ("Release to final", release)]:
        if values:
            print(f"{label} (ms) n={len(values)} median={statistics.median(values)}"
                  f" p95={sorted(values)[math.ceil(.95 * len(values)) - 1]} max={max(values)}")


def main():
    with tempfile.TemporaryDirectory(prefix="pace-speech-") as directory:
        with (Path(directory) / "cases").open("w") as manifest:
            for index, (voice, delay, powers, reference) in enumerate(CASES):
                print(delay, powers, file=manifest)
                subprocess.run(["/usr/bin/say", "-v", voice, "-o", f"{directory}/{index}.aiff", reference], check=True)
        subprocess.run(["bash", "scripts/test-pace.sh", "PaceSpeechReplayTests"], cwd=ROOT, check=True,
                       env={**os.environ, "TEST_RUNNER_PACE_SPEECH_REPLAY": directory})
        with LOG.open(errors="replace") as log:
            summarize(log)


if __name__ == "__main__":
    main()
