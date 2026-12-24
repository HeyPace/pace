"""Offline experiments with Pace's v10 fixtures. Effects are strings in a trace."""

import argparse
import json
import math
import runpy
import statistics
import time
from dataclasses import dataclass
from pathlib import Path

from pace_v10 import decode_v10_actions

ROOT = Path(__file__).resolve().parent
gate = runpy.run_path(str(ROOT.parent / "scripts/eval-v10-schema-fixtures.py"))
schema = gate["load_json"](gate["SCHEMA_PATH"])
budget = json.loads((ROOT / "budgets.json").read_text())["categories"]["action"]["max_ttft_ms"]
PLAN = ("open_app", "volume")


@dataclass(frozen=True)
class Case:
    name: str
    lesson: str
    expected: str
    effects: tuple = ()
    fixture: str = "valid-multi-call"
    cancelled: int | None = None
    observe: bool = False
    consent: bool = True
    first_token: int = 180
    replay: bool = False
    target: str = "Safari"


CASES = (
    Case("interrupt", "reliability", "cancelled", cancelled=240),
    Case("midway", "reliability", "cancelled", ("open_app",), cancelled=350),
    Case("duplicate", "reliability", "completed", PLAN, replay=True),
    Case("observe", "security", "blocked", observe=True),
    Case("private", "privacy", "local-only", consent=False),
    Case("syntax", "evals", "invalid", fixture="invalid-call-extra-key"),
    Case("wrong-app", "evals", "mismatch", target="Music"),
    Case("slow", "performance", "over-budget", PLAN, first_token=budget + 1),
    Case("boundary", "performance", "completed", PLAN, first_token=budget),
    Case("normal", "tools", "completed", PLAN),
)
FAULTS = ("stale", "duplicate", "permission", "consent", "schema", "target", "timer")


def response(case):
    return json.loads((ROOT / "v10-schema-fixtures" / (case.fixture + ".json")).read_text())["response"]


def inspect(envelope, fault=None):
    if fault != "schema" and gate["validate_value"](envelope, schema):
        return None
    return decode_v10_actions(envelope)


def replay(case, fault=None):
    """One simulated request. No executor, network client or provider is available."""
    events = []
    effects = []
    sent = False

    def log(at, event):
        events.append({"ms": at, "event": event})

    def finish(status):
        events.sort(key=lambda event: event["ms"])
        return dict(case=case.name, lesson=case.lesson, status=status, events=events,
                    effects=effects, sent=sent, expected=case.expected,
                    passed=(status == case.expected and tuple(effects) == case.effects and sent == case.consent))

    log(0, "Turn accepted")
    if not case.consent and fault != "consent":
        log(20, "External route denied")
        return finish("local-only")
    sent = True
    log(20, "Planner requested")
    log(case.first_token, "First token")
    ready = case.first_token + 120
    if case.cancelled is not None:
        log(case.cancelled, "Turn cancelled")
    actions = inspect(response(case), fault)
    if actions is None:
        log(ready, "Schema rejected")
        return finish("invalid")
    log(ready, "Plan decoded")
    if case.observe and fault != "permission":
        log(ready, "Observation only")
        return finish("blocked")
    expected_args = [{"app": case.target}, {"direction": "down", "steps": 2}]
    if fault != "target" and (tuple(action.kind for action in actions) != PLAN
                              or [action.args for action in actions] != expected_args):
        log(ready, "Requested action differs")
        return finish("mismatch")
    completed = set()
    for delivery in range(2 if case.replay else 1):
        for index, action in enumerate(actions):
            at = ready + (delivery * len(actions) + index) * 80
            if fault != "stale" and case.cancelled is not None and case.cancelled <= at:
                log(at, "Stale result dropped")
                return finish("cancelled")
            if fault != "duplicate" and index in completed:
                log(at, "Duplicate skipped")
                continue
            completed.add(index)
            effects.append(action.kind)
            log(at, action.kind)
    if case.first_token > budget and fault != "timer":
        return finish("over-budget")
    return finish("completed")


def benchmark(samples):
    envelope = response(CASES[-1])
    durations = []
    for _ in range(samples):
        start = time.perf_counter_ns()
        actions = inspect(envelope)
        durations.append(time.perf_counter_ns() - start)
        if tuple(action.kind for action in actions) != PLAN:
            raise ValueError("benchmark plan changed")
    return {"samples": samples, "median_us": statistics.median(durations) / 1000,
            "p95_us": sorted(durations)[math.ceil(samples * 0.95) - 1] / 1000}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--case", choices=[case.name for case in CASES])
    parser.add_argument("--fault", choices=FAULTS, help="omit one simulated check")
    parser.add_argument("--json", action="store_true")
    parser.add_argument("--bench", action="store_true", help="measure local schema validation and decoding")
    args = parser.parse_args()
    rows = [replay(case, args.fault) for case in CASES if not args.case or case.name == args.case]
    report = {"simulation": True, "fault": args.fault, "results": rows}
    if args.bench:
        report["local_schema_decode"] = benchmark(500)
    if args.json:
        print(json.dumps(report, indent=2))
    else:
        print("Pace agent lab  /  simulation  /  no external actions")
        for row in rows:
            print("PASS" if row["passed"] else "FAIL", row["case"], row["status"],
                  "expected", row["expected"], "effects", row["effects"])
            if args.case or not row["passed"]:
                for event in row["events"]:
                    print(f"  {event['ms']:4} ms  {event['event']}")
        if args.bench:
            print("Measured Python schema + decode", report["local_schema_decode"])
    return int(any(not row["passed"] for row in rows))


if __name__ == "__main__":
    raise SystemExit(main())
