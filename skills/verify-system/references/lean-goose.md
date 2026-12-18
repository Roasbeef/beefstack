# Lean models tied to Go, and Goose proofs of Go bodies

`/lean-go-review` covers a one-off PR review: Lean emits a Go test with
literal rows, run against base and head. This file covers a standing model
that lives in the repo, is checked in CI, and stays honest against the Go
code over time. Worked examples: Wavelength `formal/lean/{arkchannel,assets}`
and `formal/goose` (public; numbers below are from it); btcwallet
`formal/lean` (same pattern, no CI). Templates: `assets/lean`, `assets/goose`.
Install Lean with `elan`; the `lean-toolchain` file selects the version.

## 1. Layout

One Lake project per model, core Lean only (no Mathlib), so a cold build is
seconds:

```
formal/lean/<model>/
  lakefile.toml        # warningAsError = true; lean_lib, lean_exe vectors, lean_exe oracle
  lean-toolchain       # pinned, e.g. leanprover/lean4:v4.34.1
  <Model>/Model.lean   # the transcription
  <Model>/Enum.lean    # bounded domain enumeration
  <Model>/Vectors.lean # vector generation from the same defs the theorems use
  <Model>/Theorems.lean, Progress.lean
  Main.lean            # prints vectors.jsonl
  Oracle.lean          # long-lived query process
  Axioms.lean + axioms.txt   # one #print axioms per exported theorem, golden output
  vectors.jsonl        # checked in
  check.sh, README.md, FINDINGS.md
```

`warningAsError` makes any `sorry` fail the build.

## 2. Transcribe, one Lean def per Go function

- Go enums become `inductive ... deriving DecidableEq`, with `toNat`,
  `ofNat?` and `name` mirroring the wire codes and `String()`.
- Persisted state is a structure of `Bool`s and `Option Nat` atoms.
- Each Go handler is a computable `def` returning `Except Err (...)`, with
  **one `Err` constructor per Go rejection site**, so a guard that fails for
  the wrong reason is a divergence.
- Ordered validation is an ordered `List (Bool × Err)` consumed by
  `firstFailure`, so the first failing check is the one Go reports.
- Go `int64` arithmetic becomes `Int` with every Go overflow guard as an
  explicit branch.
- Loops become structural recursion of the same shape (induction then
  mirrors the Go loop).
- Abstract what you cannot model, and say so: signed payloads become atoms
  that are always valid; ID equality becomes a `hit : Bool` on the event.
  Then the Go bridge only exercises the accepting branch of payload checks.
  Put that sentence in the README.
- Keep functions computable (`Bool`, `List`, fuelled `Nat`) so `decide` can
  evaluate them. Ban `native_decide`: it trusts the compiler.

## 3. What to prove

- **Universal step theorems** over all states and events: the step preserves
  validity, terminal states stay terminal, a barrier holds, authority follows
  origin. Proofs are mostly `unfold; split; simp_all` and `cases p <;> rfl`.
- **Codes:** `∀ n < 256, (ofNat? n).isSome ↔ ...` by `decide`.
- **Negative results beside the positive ones.** State the property you want
  (every valid non-terminal snapshot can make progress), then prove it
  fails, with a concrete reachable counterexample by `decide`
  (`run world initial trace = stuckState`). These found real bugs.
- **Scenarios** on concrete terms by `decide`.
- **Bounded domains**: two atoms are enough to exercise every equality
  check. The arkchannel enumeration yields 1,836 valid snapshots of 1.6M
  candidates.
- **Axiom audit** on every build: only `propext`, `Quot.sound`
  (and `Classical.choice` if used). Compare with a golden file.

## 4. The Go link (this is where the value is)

**Vectors.** `lake exe vectors` prints JSONL generated from the same defs
the theorems are about: every event from every reachable snapshot (6,479
step vectors in the source campaign), validation results for valid snapshots plus a few invalid
samples per error class, codes, and authority. Checked in; `check.sh`
regenerates and `cmp`s, so a model edit without regenerating fails.

**Replay test against production.**

```go
func TestXLeanVectors(t *testing.T) {
        fixture := newLeanFixture(t)          // real signed fixtures
        divergences := map[string]string{}
        for _, v := range readLeanVectors(t) {
                var diffs []string
                switch v.Kind {
                case "step":
                        pre := fixture.snapshot(parseSnap(v.Pre))
                        diffs = compareStep(v, fixture.runStep(t, pre, v.Event))
                case "pending":
                        diffs = fixture.replayPending(v)
                default:
                        t.Fatalf("unknown kind %q", v.Kind)
                }
                if len(diffs) > 0 {
                        divergences[vectorID(v)] = strings.Join(diffs, "; ")
                }
        }
        // Fail if any kind had zero vectors, then the exact check below.
        checkDivergences(t, divergences, knownDivergences)
}
```

`runStep` drives the **production** entry points (the FSM's process
function and the coordinator's persist decision), never a test copy.
Rejections map to the exact Go error through a table of
`Err constructor → regexp`.

**Exact known divergences.** Where model and Go intentionally differ (the
model states the intended rule, so the divergence is the bug with a concrete
input), record it with its exact diff and a reason:

```go
for id, diff := range observed {
        want, ok := known[id]
        switch {
        case !ok:
                unexpected = append(unexpected, id+": "+diff)
        case diff != want.Diff:
                changed = append(changed, id)
        }
}
for id := range known {
        if _, ok := observed[id]; !ok {
                vanished = append(vanished, id) // fixed: delete the entry
        }
}
// require.Empty on all three.
```

A fix fails the test until its entry is deleted in the same commit.

**Oracle plus rapid.** `lean_exe oracle` reads one tab-separated query per
line (`step <snap> <event>`), prints one JSON vector, flushes. Go starts it
once and:

- exhaustively checks every valid (snapshot, event) pair (91,800 in the source campaign);
- runs `rapid.Check` over random 1–40 step traces, biased 80% toward
  accepted events so traces go deep;
- draws random, mostly invalid snapshots to check validation order.

Gate it behind a build tag and an env var (`X_ORACLE_DIFF=1`, binary path in
`X_LEAN_ORACLE`). Skip only if the **default** path is unbuilt; a configured
path that does not exist fails. Read the domain from the checked-in vectors
so Go never hardcodes it.

## 5. check.sh and CI

1. `lake build` (warnings are errors).
2. `lake env lean Axioms.lean | cmp - axioms.txt`.
3. Regenerate vectors and other emitted tables; `cmp` each.
4. `go test -run '^TestXLeanVectors$'` on every package with a replay; fail on
   "no tests to run" (Go treats it as success).
5. Coverage: every emitted vector kind must be loaded by some Go test.
6. Optional oracle run under its tag.

CI: one job on an 8-CPU runner, `leanprover/lean-action` with `build: false`
(toolchain only), then each `check.sh`. Warm: 16 s to 90 s per model.

## 6. Goose and Perennial: proving the Go body itself

Use after a Lean model exists, on a pure function whose result the model
already specifies. This uses the **Lean 4 port** of Perennial (Iris-style
`{{ P }} e {{ Q }}` notation, `wp_*` tactics), not the original Rocq/Coq
Perennial, so the proofs share a toolchain with the Lean model. Build the
tools from the Perennial checkout with `go install ./cmd/goose
./cmd/proofgen`, then `lake build` the prelude once (~6 min cold).

- **Pins.** Perennial at a fixed rev; the script refuses a dirty checkout and
  requires the same `lean-toolchain` as the model.
- **Translate.** Build `goose` and `proofgen` from Perennial; per-package
  TOMLs name what to translate (`translate = ["Fn", "Type"]`; `fmt` as
  identifiers only). `diff -r` the output against committed snapshots, so a
  Go edit without regenerating fails, and so does a mutated guard.
  Goose declares every top-level name of a package, so a big package's
  snapshot churns on unrelated edits: translate it fresh, or move the target
  into a small package.
- **Spec style** (weakest precondition, partial correctness):

```lean
theorem wp_Fn (errorf : ErrorfSpec (GF := GF)) (n floor : w64) :
  {{ isPkgInit pkg }}
    (App (App (Val (@! Fn)) (Val #n)) (Val #floor))
  {{ (r : w64) (err : GoInterface), RET (PairV #r #err);
     ⌜AmountResult (Model.fn (sint.Z n) (sint.Z floor)) r err⌝ }}
```

  `AmountResult`: model `.ok v` ⇒ `err = nil ∧ r = v`; model `.error` ⇒
  `err ≠ nil ∧ r = 0`. Error kinds are not compared (Go errors are strings).
- **Premises, stated and listed.** `ErrorfSpec` (any call with integer
  arguments returns a non-nil error; nothing about the message) and
  `IsPkgInit = True` (valid only because no package variables are read).
- **Tactics.** `wp_start; wp_auto; wp_if_destruct`, match each Go guard to
  the model guard, discharge the Errorf call, then `simp [...]` and `omega`.
  Prove non-wrap from the Go guards, so no bound premise is needed.
- **Transfer.** Restate the model theorems for the Go results.
- **Audit.** `collectAxioms` on each theorem; anything outside the three
  standard axioms (including `sorryAx` from generated stubs) fails.
- **Show it is not vacuous.** Flip `>` to `>=` in a guard: the snapshot diff
  fails, and against the regenerated snapshot the proof stops compiling.
- **Good first targets:** pure, no I/O, imports only `fmt` and a numeric
  type, overflow-guarded integer arithmetic, a loop over a finite slice, a
  Lean model already proved. Next: conservation checks, an admission check,
  an FSM step after extracting a pure transition.
- **Trust boundary in the README:** Goose, Perennial semantics (64-bit `int`
  only), the kernel, each premise, the generated assumptions, partial
  correctness.
- **Cost:** cold Perennial build ~6 min, warm check ~1 min. Not in CI yet;
  a nightly or path-filtered job is the natural place.

## 7. Mistakes the reviews caught

| Mistake | Rule |
|---|---|
| Known divergences matched by ID only; a fix would have produced a different diff under the same ID, never "vanished" | Match the exact diff; confirm each entry would turn green if the Go were fixed |
| Replay composed production with a test-local copy of a check that production cannot express | A replay calls only production. If a property has no production entry point, label it model-only |
| Model refused an event in most states, and vectors covered only the two states where it agreed with Go | Vectors cover every state/event class the Go code has |
| Divergence pinned on a shared helper whose own contract was fine | Attribute it to the function whose contract is violated (the caller) |
| "Dead end" claimed permanent; a production path replaced the failed session | Name the environment assumptions; confirm the counterexample is reachable in production; separate "model refutes" from "Go reproduces" |
| Theorems true because the checks never read the field | Say which results are tautological and where the real evidence is |
| An emitted kind had no replay; a package had no tests and passed | Check replay coverage; fail on "no tests to run" |
| Deleting a Go guard left the replay green | Mutation sweep over the Go guards against each replay |
| Grid vectors repeated one early rejection thousands of times | Trim grids to one representative per class |

## 8. Gotchas

- The vector diff compares the model with the Go **on the branch under
  test**. A model edit that encodes a fix lands with or after the fix; if it
  lands first, CI goes red.
- Regenerate vectors, axioms and tables after every model edit.
- `omega` with a hypothesis like `W64 2100000000000000` overflows the kernel
  stack; derive clean `Int` facts and clear the rest.
- Run the repo formatter on the Go replay files; that was the only CI failure
  on the first formal PR.
