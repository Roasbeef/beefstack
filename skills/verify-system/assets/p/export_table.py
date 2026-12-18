#!/usr/bin/env python3
"""Normalize a P table-export counterexample into a versioned JSON table.

The export test cases announce one row per (state, operation) pair and then
stop with a sentinel assertion. P serializes enum values as integers, so this
script reads the enum declarations from the model source and writes names.
The output records the model digest so the Go conformance test can tell which
model revision the table came from.
"""

import argparse
import hashlib
import json
import re
from pathlib import Path

ENUM_RE = re.compile(r"enum\s+(\w+)\s*\{([^}]*)\}", re.S)


def enums(source):
    """Return {EnumName: [member, ...]} in declaration order."""

    out = {}
    for name, body in ENUM_RE.findall(source):
        body = re.sub(r"//[^\n]*", "", body)
        out[name] = [m.strip() for m in body.split(",") if m.strip()]

    return out


def field_enums(source, event):
    """Return {field: EnumName} for the event's payload declaration."""

    match = re.search(
        r"event\s+" + re.escape(event) + r"\s*:\s*\(([^;]*)\)\s*;", source,
        re.S,
    )
    if not match:
        raise ValueError(f"event {event} not declared")

    out = {}
    for part in match.group(1).split(","):
        name, typ = (s.strip() for s in part.split(":"))
        out[name] = typ

    return out


def main():
    """Write the normalized table."""

    parser = argparse.ArgumentParser()
    parser.add_argument("--trace", type=Path, required=True)
    parser.add_argument("--event", required=True)
    parser.add_argument("--model-src", type=Path, required=True)
    parser.add_argument("--producer", required=True)
    parser.add_argument("--tool-version", required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()

    model_dir = args.model_src.parent.parent
    sources = "\n".join(
        p.read_text() for p in sorted(model_dir.glob("*/*.p"))
    )
    enum_names = enums(sources)
    fields = field_enums(sources, args.event)

    rows = []
    for record in json.loads(args.trace.read_text()):
        if record.get("type") != "Announce":
            continue
        details = record["details"]
        if details.get("event") != args.event:
            continue
        row = {}
        for key, value in details["payload"].items():
            typ = fields[key]
            if typ in enum_names:
                value = enum_names[typ][value]
            row[key] = value
        rows.append(row)

    if not rows:
        raise SystemExit(f"no {args.event} rows in {args.trace}")

    table = {
        "schema_version": 1,
        "producer": {
            "kind": "p",
            "model": args.model_src.name,
            "testcase": args.producer,
            "tool_version": args.tool_version,
            "model_sha256": hashlib.sha256(
                args.model_src.read_bytes()
            ).hexdigest(),
        },
        "rows": rows,
    }
    args.output.write_text(json.dumps(table, indent=1) + "\n")


if __name__ == "__main__":
    main()
