# Property tests, fuzzing, differential harnesses, mutation

These are the cheap layers. `/property-based-testing`, `/mutation-testing`
and `/fuzz-test` cover the mechanics; this file says where each fit in a
campaign and what they found.

## Property tests (rapid)

- **State-machine actions with the same oracle as the DST.** Drive the FSM
  directly with `rapid` actions and check the invariant after each. It runs
  in milliseconds, so it is the first thing to write and the first thing to
  shrink a DST finding into.
- **Rapid as the driver for a model oracle.** The strongest use here: rapid
  generates traces, a Lean oracle process answers each step, production
  replays it, rapid shrinks any divergence. Freeze shrunk findings in a
  testdata file so they replay without the oracle.
- Bias generators toward accepted events (80% here) or traces never get
  deep.

## Fuzzing

- Give the DST runner a `Fuzz*` entry point over the same seed bytes; the
  fuzzer then explores seeds the swarm generator would not. Double-run one
  input in 16.
- Fuzz decoders and parsers whose input space is large. If the space is
  small (a few thousand behaviours), write an exhaustive table instead.
- Nightly: 20 minutes per target with the corpus cached between runs.

## Differential harness (btcwallet)

When a component is being replaced or upgraded, run the old and new versions
on the same inputs and compare. Two versions of the same module path cannot
link into one binary, so build one driver twice under build tags and run each as a
process speaking JSON lines against a shared backend. Compare successes as
canonical JSON and failures by sentinel. A divergence passes only through a
normalizer or a waiver with a written reason, and every waived divergence is
still logged. A per-step generator lets `ONLY=3,7,12` replay a subset with
the same choices, which is how failing sequences get minimized. On btcwallet
this found more bugs first than any other technique.

## Mutation testing as the judge

- Mutate production guards and run each verification layer against them.
  A guard whose deletion leaves the model replay, the DST and the unit tests
  green is unprotected.
- Mutate the **model** too (P mutation cells, TLA canaries, Lean guard
  mutants: 10 of 10 killed on the channel model).
- For a Goose proof, a mutated guard must break the proof.
- For a DST, temporary production mutations (amount +1, a recovery made a
  no-op, a sweep disabled) each must be killed by some seed. Revert after.

## Which layer found what (btcwallet ledger + this campaign)

| Layer | Strength |
|---|---|
| Differential harness | Regressions across versions; the most first-finds on btcwallet |
| DST | Long-runtime liveness and recovery bugs across real components |
| Lean + vectors | Wrong guards, overflow, validation order, unbound fields |
| TLA+ | Two-party interleavings with crashes; liveness under fairness |
| P | Store and actor handover races; idempotency journals |
| Code audit | Still finds a lot; the other layers re-catch its finds |

Keep one bug ledger across PRs with a "found first by / also caught by"
column. It is how the next campaign decides where to spend.
