#!/usr/bin/env python3
"""Generate the version x scenario x mutation matrix for each P model.

Each model lists its cells below. A cell fixes one configuration tuple, the
monitors it asserts and the expected result. The script writes
<model>/test/matrix_test.p (one driver machine and one test case per cell)
and <model>/test/matrix.tsv, which scripts/check.sh reads to decide whether
a cell must be green or must produce a counterexample.

Run it after changing a cell list; check.sh fails when the checked-in files
are stale.
"""

import argparse
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

GREEN = "green"
BUG = "bug"


def p_value(value):
    """Render a Python value as a P literal."""

    if isinstance(value, bool):
        return "true" if value else "false"

    return str(value)


def p_tuple(fields):
    """Render a named tuple literal, one field per line."""

    parts = [f"{key} = {p_value(val)}" for key, val in fields.items()]

    return "(" + ",\n                ".join(parts) + ")"


# ---------------------------------------------------------------------------
# Dispatch lane.
# ---------------------------------------------------------------------------

LANE_BASE = {
    "version": "LaneCurrent",
    "mutation": "LaneNoMutation",
    "lanes": 2,
    "frames": 3,
    "transientBudget": 0,
    "permanentFrame": -1,
    "appliedErrorBudget": 0,
    "crashBudget": 0,
    "ackFailureBudget": 0,
    "duplicateResend": False,
    "operatorBudget": 4,
}

LANE_SCENARIOS = {
    "Baseline": {},
    "Transient": {"transientBudget": 2},
    "Crash": {"crashBudget": 1},
    "Permanent": {"permanentFrame": 1},
    "AppliedError": {"appliedErrorBudget": 1},
    "AckDuplicate": {"ackFailureBudget": 2, "duplicateResend": True},
}

LANE_VERSIONS = [
    "LaneCurrent",
    "LaneCurrentOperator",
    "LaneRetryTransient",
    "LaneRetryTransientOperator",
]

# LANE_LIVENESS_BUGS lists the (version, scenario) cells whose liveness
# monitor must stay hot. Every other cell must be green.
LANE_LIVENESS_BUGS = {
    ("LaneCurrent", "Transient"),
    ("LaneCurrent", "Crash"),
    ("LaneCurrent", "Permanent"),
    ("LaneCurrent", "AppliedError"),
    ("LaneRetryTransient", "Permanent"),
    ("LaneRetryTransient", "AppliedError"),
}

LANE_SAFETY = ["LaneFIFO", "LaneNoDoubleDispatch"]
LANE_LIVENESS = ["LaneEveryFrameResolves"]
LANE_HOT = "LaneEveryFrameResolves detected liveness bug"

# LANE_MUTATIONS: (name, base version, scenario, mutation, monitors,
# expected text).
LANE_MUTATIONS = [
    ("ParkThenContinue", "LaneCurrent", "Transient",
     "LaneParkThenContinue", ["LaneFIFO"], "FIFO:"),
    ("DispatchOnBlocked", "LaneCurrent", "Crash",
     "LaneDispatchOnBlocked", ["LaneNoDoubleDispatch"], "DOUBLE:"),
    ("ReconcileAmbiguousReady", "LaneCurrent", "Crash",
     "LaneReconcileAmbiguousReady", ["LaneNoDoubleDispatch"], "DOUBLE:"),
    ("OperatorResolvesDispatching", "LaneRetryTransientOperator", "Baseline",
     "LaneOperatorResolvesDispatching", ["LaneNoDoubleDispatch"],
     "DOUBLE:"),
    ("MisclassifyApplied", "LaneRetryTransient", "AppliedError",
     "LaneMisclassifyApplied", ["LaneNoDoubleDispatch"], "DOUBLE:"),
]


def lane_cells():
    """Return the dispatch-lane matrix."""

    cells = []
    for version in LANE_VERSIONS:
        short = version.removeprefix("Lane")
        for scenario, overrides in LANE_SCENARIOS.items():
            cfg = dict(LANE_BASE, version=version, **overrides)
            cells.append({
                "name": f"Lane{short}{scenario}Safety",
                "cfg": cfg,
                "specs": LANE_SAFETY,
                "expect": GREEN,
                "text": "",
            })
            live_bug = (version, scenario) in LANE_LIVENESS_BUGS
            cells.append({
                "name": f"Lane{short}{scenario}Liveness",
                "cfg": cfg,
                "specs": LANE_LIVENESS,
                "expect": BUG if live_bug else GREEN,
                "text": LANE_HOT if live_bug else "",
            })

    for name, version, scenario, mutation, specs, text in LANE_MUTATIONS:
        cfg = dict(
            LANE_BASE, version=version, mutation=mutation,
            **LANE_SCENARIOS[scenario],
        )
        cells.append({
            "name": f"LaneMutation{name}",
            "cfg": cfg,
            "specs": specs,
            "expect": BUG,
            "text": text,
        })

    return cells


# ---------------------------------------------------------------------------
# Control request journal.
# ---------------------------------------------------------------------------

CTL_BASE = {
    "version": "CtlCurrent",
    "mutation": "CtlNoMutation",
    "unavailableBudget": 0,
    "canceledBudget": 0,
    "permanent": False,
    "exactClassifier": True,
    "crashBudget": 0,
    "commitFailureBudget": 0,
    "duplicateBudget": 1,
    "clientAttempts": 8,
}

CTL_SCENARIOS = {
    "Baseline": {},
    "Unavailable": {"unavailableBudget": 1},
    "Canceled": {"canceledBudget": 1},
    "CanceledOpaque": {"canceledBudget": 1, "exactClassifier": False},
    "Crash": {"crashBudget": 1},
    "CrashOpaque": {"crashBudget": 1, "exactClassifier": False},
    "CommitFailure": {"commitFailureBudget": 1},
    "Permanent": {"permanent": True},
}

CTL_VERSIONS = ["CtlCurrent", "CtlRetryableTransient"]

CTL_GROUPS = {
    "Claim2": (["CtlNoTransientDurable"], "CLAIM2:"),
    "AtMostOnce": (["CtlAtMostOnce"], "TWICE:"),
    "Liveness": (
        ["CtlEventuallyAnswered"],
        "CtlEventuallyAnswered detected liveness bug",
    ),
}

# CTL_BUGS lists the (version, scenario, group) cells that must find a bug.
CTL_BUGS = {
    ("CtlCurrent", "Unavailable", "Claim2"),
    ("CtlCurrent", "Canceled", "Claim2"),
    ("CtlCurrent", "CanceledOpaque", "Claim2"),
    ("CtlCurrent", "Unavailable", "Liveness"),
    ("CtlCurrent", "Canceled", "Liveness"),
    ("CtlCurrent", "CanceledOpaque", "Liveness"),
    ("CtlCurrent", "CrashOpaque", "Liveness"),
    ("CtlCurrent", "CommitFailure", "Liveness"),
    ("CtlRetryableTransient", "CanceledOpaque", "Liveness"),
    ("CtlRetryableTransient", "CrashOpaque", "Liveness"),
    ("CtlRetryableTransient", "CommitFailure", "Liveness"),
}

CTL_MUTATIONS = [
    ("ExecuteInDoubt", "CtlCurrent", "CommitFailure", "CtlExecuteInDoubt",
     "AtMostOnce"),
    ("ReconcileAmbiguousRetryable", "CtlCurrent", "CrashOpaque",
     "CtlReconcileAmbiguousRetryable", "AtMostOnce"),
    ("CanceledAsRetryable", "CtlRetryableTransient", "Canceled",
     "CtlCanceledAsRetryable", "AtMostOnce"),
]


def ctl_cells():
    """Return the control journal matrix."""

    cells = []
    for version in CTL_VERSIONS:
        short = version.removeprefix("Ctl")
        for scenario, overrides in CTL_SCENARIOS.items():
            cfg = dict(CTL_BASE, version=version, **overrides)
            for group, (specs, text) in CTL_GROUPS.items():
                bug = (version, scenario, group) in CTL_BUGS
                cells.append({
                    "name": f"Ctl{short}{scenario}{group}",
                    "cfg": cfg,
                    "specs": specs,
                    "expect": BUG if bug else GREEN,
                    "text": text if bug else "",
                })

    for name, version, scenario, mutation, group in CTL_MUTATIONS:
        cfg = dict(
            CTL_BASE, version=version, mutation=mutation,
            **CTL_SCENARIOS[scenario],
        )
        specs, text = CTL_GROUPS[group]
        cells.append({
            "name": f"CtlMutation{name}",
            "cfg": cfg,
            "specs": specs,
            "expect": BUG,
            "text": text,
        })

    return cells


# ---------------------------------------------------------------------------
# Incoming payment bridge.
# ---------------------------------------------------------------------------

# With delta 2 and auto-fail height 14 the last height that may start a
# private HTLC is 4 (current + 2P + 6 <= A), its latest expiry is 6 and its
# latest on-chain reveal is 8, six blocks before the auto-fail height.
BR_BASE = {
    "version": "BrLnd",
    "mutation": "BrNoMutation",
    "startHeight": 0,
    "autoFail": 14,
    "delta": 2,
    "endHeight": 20,
    "offlineBlocks": 0,
    "crashBudget": 0,
    "longOutage": False,
}

BR_SCENARIOS = {
    "Baseline": {},
    "Late": {"startHeight": 5},
    "ClientOffline": {"offlineBlocks": 8},
    "Crash": {"crashBudget": 1},
    "LongOutage": {"crashBudget": 1, "longOutage": True},
}

BR_VERSIONS = ["BrLnd", "BrPaymentService", "BrObserverFailsStuck"]

BR_GROUPS = {
    "Safety": (["BrNoSettleBeforePreimage", "BrAtomic", "BrCLTV"], "VALUE:"),
    "Liveness": (
        ["BrReachesTerminal"],
        "BrReachesTerminal detected liveness bug",
    ),
}

# BR_BUGS lists the (version, scenario, group) cells that must find a bug.
BR_BUGS = {
    ("BrLnd", "LongOutage", "Liveness"),
    ("BrPaymentService", "Baseline", "Liveness"),
    ("BrPaymentService", "Late", "Liveness"),
    ("BrPaymentService", "ClientOffline", "Liveness"),
    ("BrPaymentService", "Crash", "Liveness"),
    ("BrPaymentService", "LongOutage", "Liveness"),
}

BR_MUTATIONS = [
    ("SettleBeforeDurable", "BrLnd", "Baseline", "BrSettleBeforeDurable",
     "EARLY:"),
    ("DropCLTVCheck", "BrLnd", "Late", "BrDropCLTVCheck", "CLTV:"),
    ("ObserverFailsPending", "BrLnd", "Baseline", "BrObserverFailsPending",
     "VALUE:"),
]


def br_cells():
    """Return the payment bridge matrix."""

    cells = []
    for version in BR_VERSIONS:
        short = version.removeprefix("Br")
        for scenario, overrides in BR_SCENARIOS.items():
            cfg = dict(BR_BASE, version=version, **overrides)
            for group, (specs, text) in BR_GROUPS.items():
                bug = (version, scenario, group) in BR_BUGS

                # An outage across the auto-fail height can lose the public
                # leg of a private payment that settles meanwhile. That is
                # the documented operating assumption, checked once by
                # BrLndLongOutageValue, so the other outage cells leave
                # BrAtomic out.
                if scenario == "LongOutage" and group == "Safety":
                    specs = [s for s in specs if s != "BrAtomic"]
                cells.append({
                    "name": f"Br{short}{scenario}{group}",
                    "cfg": cfg,
                    "specs": specs,
                    "expect": BUG if bug else GREEN,
                    "text": text if bug else "",
                })

    specs = BR_GROUPS["Safety"][0]
    cells.append({
        "name": "BrLndLongOutageValue",
        "cfg": dict(BR_BASE, **BR_SCENARIOS["LongOutage"]),
        "specs": specs,
        "expect": BUG,
        "text": "VALUE: public HTLC failed (by hub: False)",
    })
    for name, version, scenario, mutation, text in BR_MUTATIONS:
        cfg = dict(
            BR_BASE, version=version, mutation=mutation,
            **BR_SCENARIOS[scenario],
        )
        cells.append({
            "name": f"BrMutation{name}",
            "cfg": cfg,
            "specs": specs,
            "expect": BUG,
            "text": text,
        })

    return cells


MODELS = {
    "dispatchlane": {
        "module": "LaneModule",
        "machines": [
            "LaneHarness", "LaneWorld", "LaneProcess", "LaneConsumer",
            "LaneClient", "LaneOperator",
        ],
        "harness": "LaneHarness",
        "cells": lane_cells,
    },
    "controljournal": {
        "module": "CtlModule",
        "machines": [
            "CtlHarness", "CtlWorld", "CtlProcess", "CtlHandler",
            "CtlClient",
        ],
        "harness": "CtlHarness",
        "cells": ctl_cells,
    },
    "paymentbridge": {
        "module": "BrModule",
        "machines": [
            "BrHarness", "BrWorld", "BrProcess", "BrHandler", "BrObserver",
        ],
        "harness": "BrHarness",
        "cells": br_cells,
    },
}


def render(model_name, model):
    """Render the P test file and the manifest for one model."""

    cells = model["cells"]()
    lines = [
        f"// matrix_test.p - Generated by scripts/gen_matrix.py {model_name}.",
        "// Do not edit by hand; edit the cell list and regenerate.",
        "",
        f"module {model['module']} = {{ " +
        ", ".join(model["machines"]) + " };",
        "",
    ]
    manifest = []
    for cell in cells:
        machine = f"Cell{cell['name']}"
        lines += [
            f"machine {machine} {{",
            "    start state Init {",
            "        entry {",
            f"            new {model['harness']}(" +
            p_tuple(cell["cfg"]) + ");",
            "        }",
            "    }",
            "}",
            "",
            f"test tc{cell['name']} [main={machine}]:",
            "  assert " + ", ".join(cell["specs"]) +
            f" in (union {model['module']}, {{ {machine} }});",
            "",
        ]
        manifest.append(
            "\t".join([f"tc{cell['name']}", cell["expect"], cell["text"]])
        )

    return "\n".join(lines), "\n".join(manifest) + "\n"


def main():
    """Write or check the generated matrix files."""

    parser = argparse.ArgumentParser()
    parser.add_argument("model", choices=sorted(MODELS))
    parser.add_argument(
        "--check", action="store_true",
        help="fail if the checked-in files differ from the generated ones",
    )
    args = parser.parse_args()

    test_p, manifest = render(args.model, MODELS[args.model])
    test_dir = ROOT / args.model / "test"
    outputs = {
        test_dir / "matrix_test.p": test_p,
        test_dir / "matrix.tsv": manifest,
    }
    stale = False
    for path, content in outputs.items():
        if args.check:
            if not path.exists() or path.read_text() != content:
                print(f"stale generated file: {path}", file=sys.stderr)
                stale = True
            continue
        path.write_text(content)

    if stale:
        sys.exit(1)


if __name__ == "__main__":
    main()
