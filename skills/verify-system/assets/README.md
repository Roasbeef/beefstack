# Templates

Working scripts copied from a real campaign. Each hardcodes model names,
package paths and pins from that project: search for them and replace.

| File | What it does |
|---|---|
| `tla/check-pluscal.sh` | PlusCal stale-translation guard (retranslate a copy, `cmp`), tla2tools pinned by SHA-256, one TLC run per `expected.txt` line, exact violation text |
| `tla/check-versions.sh` | Pure TLA+ with `Version` appended per run, parallel runs (`TLC_JOBS`, private tmpdir), rejects non-temporal PROPERTYs, result-count check |
| `lean/check.sh` | `lake build`, axiom audit vs `axioms.txt`, regenerate and `cmp` vectors, Go vector replay, optional oracle run |
| `lean/check-multi-package.sh` | Same, plus: every emitted vector kind is loaded by some Go test; fails on "no tests to run" |
| `goose/check.sh` | Pinned Perennial (Lean port) rev, clean-checkout check, toolchain match, translate + `diff -r` snapshots, compile proofs, axiom audit |
| `p/gen_matrix.py` | Version x scenario x mutation matrix to `matrix_test.p` and `matrix.tsv`; `--check` for staleness |
| `p/check.sh` | P 3.0.4 on .NET 8; each cell under random and PCT; green must pass both, bug cells must show the tagged text; table export `cmp`; Go replay |
| `p/export_table.py` | Normalizes a P table export into JSON with the model source digest |
