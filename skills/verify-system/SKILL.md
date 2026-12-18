---
name: verify-system
description: "Use when the user wants a concurrent or distributed Go system verified, formal models (Lean, Goose, TLA+/PlusCal, P) or a deterministic simulation test added, or existing models audited. Picks a tool per property, ties every model to production code (vectors, oracles, table replay), makes each check prove it can fail, triages findings, and wires CI. Invoke via /verify-system."
argument-hint: "<subsystem or repo> [--layers=lean,tla,p,goose,dst,pbt] [--audit-only]"
---

# Verify a system

Each verification tool answers a different question, and each can pass while
checking nothing. A model that is not tied to the code verifies the model. A
property that cannot fail verifies nothing. A DST whose fakes differ from
production finds the fakes' bugs. This skill composes the tools so that
every check is tied to the production code and has shown that it can fail.

Read the reference for each layer before building it:

| Layer | Reference | Also see |
|---|---|---|
| Lean model + vectors + oracle, Goose proofs | `references/lean-goose.md` | `/lean-go-review` |
| TLA+/PlusCal, P | `references/tla-p.md` | |
| DST with heavy real dependencies | `references/dst-heavy.md` | `/dst` (read first) |
| Property tests, fuzzing, differential, mutation | `references/property-fuzz-diff.md` | `/property-based-testing`, `/mutation-testing` |
| Running it with agents, fix stacks, CI | `references/campaign.md` | `/session-log`, `/advisor-review` |
| Working check scripts to adapt | `assets/README.md` | |

## 1. Map the system and its known gaps

Write or read an architecture document first (`/arch-doc`): owners of each
piece of state, the state machines with their exact transitions, every
boundary where the outside world enters (network, store, clock, peer, chain),
and the known gaps. Verify each gap claim against the code; then file the
real ones as issues. Those issues are the **recall targets**: the campaign is
judged by whether generic models and swarms rediscover them without a
property or fault written for them.

Survey prior art in the same codebase or by the same authors (seed formats,
model layouts, CI jobs) and reuse it.

## 2. Pick a tool per property

| Question | Tool |
|---|---|
| Is this state machine's step right for every state and event? Are guards ordered and overflow-safe? | Lean model, vectors, oracle |
| Does this Go function body compute exactly what the model says? | Goose/Perennial |
| Can two parties with crashes and retries wedge, race or lose a signal? Does it always resolve under fairness? | TLA+/PlusCal |
| Can durable stores and actor handovers lose, duplicate or reorder work? Is an idempotency journal right? | P, with table replay |
| What breaks after months of real runtime across the real components? | DST |
| Did a rewrite change behaviour? | Differential harness |
| Do the tests catch a broken guard? | Mutation testing |

Do not build all of them for everything. A single-goroutine pure function
needs a property test and maybe Lean; a two-endpoint protocol with durable
state needs TLA+, P and a DST.

Then present the plan once with `AskUserQuestion`: the layers chosen, what
each will check, and the cost (full plan, a cheaper subset, or audit only).
With `--layers` the user has already chosen; with `--audit-only`, skip to
the audit below and build nothing.

**Auditing existing models.** For each layer that exists, check the items
in section 3 and 4: is there a mechanical link to production, a staleness
check for every generated file, a canary or mutation per property, exact
expected outcomes, and a CI job? Run it once and record the time. Each
missing item is a finding; rank by how likely it hides a bug.

## 3. Tie every model to the code

A model is trustworthy only with a mechanical link to production:

- **Lean**: vectors generated from the same definitions the theorems cover,
  replayed against the production entry points, with exact known
  divergences that fail when they vanish; a long-lived oracle that rapid
  drives.
- **Goose**: the Go body translated, snapshot-diffed, and proved against the
  Lean function.
- **TLA+**: an action-to-function table with `file:line`, a `Current` version
  equal to the code at the base, one gate per fix.
- **P**: one table function for all durable changes, exported and replayed
  against the real SQL store and FSM with a source digest.
- **DST**: production code everywhere above the simulated boundary; fakes
  call production validators and constructors.

Every generated artifact (translations, vectors, axioms, matrices, tables)
gets a staleness check that fails CI.

## 4. Make every check prove it can fail

- **Canaries**: every TLA+ property has a config that must violate it; every
  P monitor has a mutation cell that must fire it with a tagged message; the
  script fails when a canary stops failing.
- **Exact expectations**: violated means the specific property with the
  expected text, not any non-zero exit. A result count must match the
  expected-line count.
- **Mutation**: flip production guards and check that each layer kills them;
  for Goose, a flipped guard must break the proof.
- **Blind recall**: revert a known fix, run the generic swarm with excuses
  off, record runs-to-find.
- **Ask what makes a passing property hold.** Several held only because the
  adversary never moved or a slot cleared on restart. Mutate that cause.
- **Name what is tautological** (a theorem true because the check never reads
  the field) and where the real evidence is.

## 5. Run it

Use `/session-log` for the plan and notebook; the campaign will cross
context compactions. Workstreams run in parallel in their own worktrees with
a common brief (`references/campaign.md`). Short runs locally; swarms,
long fuzzing and big sweeps on a shared remote box under `nice` with a
process cap. Model checkers and provers often need a local toolchain.

## 6. Triage findings

Each counterexample or failing seed is one of: production bug, harness or
model artifact, policy gap. Before filing a production bug:

1. Reproduce it against production on the default branch, not the harness
   branch.
2. Ask which fake or abstraction the finding depends on. Most false findings
   in these campaigns came from a fake stricter or weaker than production, or
   from a model missing a transition the code has.
3. Name the environment assumptions; separate "model refutes" from "code
   reproduces".
4. Grep every repo for callers before claiming none exist.
5. Have a second reader verify the draft; scan it for private context if the
   tracker is public.

Record findings that do not reproduce as "not reproduced", not silently
dropped. Keep one bug ledger with a "found first by" column.

## 7. Fix, then update the models

Fix in stacked PRs, one cluster per PR, each with a test that fails without
the fix. Run end-to-end tests against any behaviour change before pushing:
unit fakes miss inline paths. After the fixes merge, flip the model
expectations (TLA lines, Lean divergences, DST known failures and excuses)
in the same commit as the spec change. Fixes that flip nothing are partial:
say "part of".

## 8. Keep it in CI

- Per PR: Lean `check.sh`, TLA `check.sh` (or a fast subset), P matrix,
  vector replays, DST corpus double-run, `go build`/`go vet` with every
  build tag the harnesses use, and those tags in the linter config.
- Nightly: swarms, fuzzing with a cached corpus, long P schedule counts,
  Goose; a failing night opens or comments on an issue and a passing night
  closes it.
- The repo formatter and linter on every commit before push.

## What not to do

- Do not trust an agent's or a tool's summary; re-run the claim.
- Do not replay a test copy of production logic; replay production or label
  the property model-only.
- Do not land a model change that encodes a fix before the fix merges.
- Do not widen an excuse, a waiver or a known divergence to make a run pass.
- Do not report a number the tools did not print.
- Do not claim a fix "fixes" an issue whose model lines did not flip.
