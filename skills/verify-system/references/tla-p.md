# TLA+/PlusCal and P, tied to the code

TLA+ explores every interleaving of a few processes at a small bound, with
crashes and fairness. P explores actor and store races under random and PCT
schedules with fault budgets, and its tables replay against the real stores.
Worked examples (the first public, the others private and illustrative):
Wavelength `formal/tla-models/arkchannel`, a PlusCal model of a client and a
coordinator ("hub") opening and closing a payment channel; two pure TLA+
models of an operator's asset transfer rounds; three P models of the hub's
durable message lane, idempotent control journal and payment bridge.
Templates for all of them are in `assets/`. Numbers below are from that
campaign.

Terms used in examples: PONR is a protocol's point of no return (after it,
failing back is no longer safe); a lease is a reservation of a shared
funding output (a "float") for one client's transfer; PCT is P's
probabilistic concurrency testing scheduler (`--sch-pct`).

## 1. TLA+: one spec, a version constant, one config per scenario

- `CONSTANTS Version, Faults, Crashable, MaxCrashes, ...`, with
  `ASSUME Version \in {"Current", "Proposed"}`. `Current` is the code at the
  base commit; each fix is a gate (`Proposed == Version = "Proposed"`, or one
  boolean per fix such as `Binds`, `Recovers`).
- Prefer one version per fix plus `AllFixed`. Run each single fix against
  the scenarios of the gaps it closes; residuals stay visible
  (`AllFixed LeaseTimeoutHog CommittedNeverFails violated` is a documented,
  by-design residual).
- A `.cfg` is a scenario: the fault set and bounds. `Current*` and
  `Proposed*` configs differ only in `Version`, so the transition system is
  shared and the comparison is honest.
- **One fault per `Current*` scenario**, plus a combined one. With all faults
  on, TLC reports whichever violation it reaches first and a fault enabled
  only in the combined scenario can be masked (a lost-reply fault was).
- **Crash model:** every step is one durable write or one remote call. A
  crash after any step loses volatile state (call stack, resume worker,
  uncommitted reservations) and keeps rows, channels, mailbox. Bound it
  (`MaxCrashes = 1`).
- **Fairness decides what liveness means.** Weak fairness for workers, peer
  lane, operator, clock, restart; none for the environment, crash, expiry.
  Keep expiry out of `Spec` and add an `ExpirySpec` with `WF_vars(Expiry)`,
  so properties ask "does the protocol resolve without waiting for expiry".
  Choosing strong fairness for an adversary can hide an attack (lease
  cycling was invisible under SF).
- State-space control: 1 channel, 1 or 2 floats, crash bound 1, fault
  subsets, shared booleans for time, steps collapsed into single atomic
  durable writes. The asset runs stay under ~1,000 states each.

## 2. `expected.txt` is the contract

```
# config  spec  kind  property  outcome
CurrentCloseRace  Spec  PROPERTY  CoopResolves      violated
ProposedClose     Spec  PROPERTY  CoopResolves      holds
ProposedChain     Spec  INVARIANT NeverForceClosed  violated   # canary
```

`check.sh`, for each line:

1. Build a per-run cfg: the scenario cfg, `SPECIFICATION <spec>`, and exactly
   one `<kind> <property>`. **One TLC run per property**, so a violation of
   one never hides another, and each gets its own trace (shortest for a
   safety violation under BFS; liveness traces are not minimal).
2. `holds` needs exit 0. `violated` needs a non-zero exit **and** the exact
   text (`Invariant X is violated`, `Temporal properties were violated`, or
   `Action property X is violated` for a `[][A]_vars` property). A
   crash or a different violation fails.
3. Fail if the number of results differs from the number of lines, so a
   dying run cannot pass silently. Reject malformed lines.
4. Refuse a `PROPERTY` whose definition has no temporal operator
   (`<> [] ~> WF_ SF_`): TLC checks a state predicate given as PROPERTY on
   the initial state only, so it false-passes. State predicates are
   INVARIANTs.

**Stale-translation guard (PlusCal).** TLC reads the translation, not the
algorithm. tla2tools 1.7.x writes no checksum; 1.8+ writes one but TLC only
warns on a mismatch. Copy the module to a temp dir, run `pcal.trans -nocfg`, `cmp`
with the checked-in file, and fail on a difference.

Pin `tla2tools.jar` by SHA-256 and cache it. A run looks like:

```
java -XX:+UseParallelGC -Djava.io.tmpdir="$tmp" -cp tla2tools.jar \
  tlc2.TLC -deadlock -cleanup -workers 1 -metadir "$meta" \
  -config run.cfg Model.tla
```

`-deadlock` turns deadlock checking **off**, on purpose: a PlusCal process
that finishes would otherwise be reported as a deadlock. A wedge must then
be caught by a liveness property or an invariant. Use a per-run `-metadir`, and a private
`-Djava.io.tmpdir` when runs go in parallel (`xargs -P`). Times: 312 small
asset runs in ~50 s at 8 jobs; the two-endpoint channel model ~10 min at 6
workers.

## 3. Tie it to the code

- README table: model step → Go function, with `file:line`
  (`fin5` → `finishFunding`'s remote finality notice).
- Each `Current` gap gets a README section: the TLC trace, the code lines, a
  classification (production bug, by-design gap, by design) and the
  proposed fix.
- List the abstractions (one channel, atomic remote call). Derive coverage
  claims from the cfg files, never from memory: a README once claimed crash
  coverage for configs that enabled no crash.

**When a fix lands, flip lines.** The TLA model has no Go vectors, so merging
a fix changes nothing until the spec does. Per fix: copy the model, make
`Current` take that fix's branch, retranslate, run the targeted config; then
an `all` variant over every expected line that prints each line whose
outcome changed. On the six-fix channel stack exactly 8 lines flipped
violated → holds. Partial fixes flip nothing; say "part of" in the PR, not
"fixes". Land the spec edit and the flips **after** the fix merges, in one
commit, so the model never describes code `main` lacks.

## 4. P: machines, monitors, matrix

- **One World machine holds every durable fact** (mailbox, receipt table,
  lnd state); each request to it is one atomic step. A Process machine is
  one daemon incarnation; crashes bump an epoch, and the World drops requests
  from older epochs (commit before the crash, or never).
- Machines never block in a receive; a stall shows up as a hot monitor at
  the end.
- Nondeterminism with `$` and `choose`, bounded by fault budgets.
- **Safety monitors** assert with a tagged message (`"FIFO:"`, `"DOUBLE:"`)
  so a bug cell can require the right bug.
- **Liveness monitors** use hot states:

```p
spec EveryFrameResolves observes eAdmitted, eResolved {
  var open: set[int];
  start cold state Idle {
    ignore eResolved;
    on eAdmitted do (f: int) { open += (f); goto Pending; }
  }
  hot state Pending {
    on eAdmitted do (f: int) { open += (f); }
    on eResolved do (f: int) {
      open -= (f);
      if (sizeof(open) == 0) { goto Idle; }
    }
  }
}
```

- **Versions and mutations are enums.** Versions: `Current` (production at
  the base), plus each fix. Mutations each break one rule and must make one
  named monitor fire: the P analog of a canary.
- **Matrix generator** (a Python script) writes one test case per (version,
  scenario) for safety and a separate one for liveness, plus mutation cells,
  and a TSV of `testcase  green|bug  expected-text`. `--check` fails if the
  generated files are stale. Here: 138 cells, 35 expecting a bug.
- **Schedules:** each cell under random and `--sch-pct 3`, fixed seed,
  `--schedules 200 --max-steps 5000 --fail-on-maxsteps`. Green cells must
  pass both; bug cells must produce the expected tagged text from at least
  one. Bug rates can be as low as 0.03% (btcwallet), so raise schedules to
  10k for a model whose bugs are rare. Full run ~25 min.

## 5. P table replay against production

What ties the P model to production:

1. Every machine changes durable state through one table function
   (`ReceiptApply(state, op)`).
2. An export test announces one row per (state, op) pair and ends with a
   sentinel assert. A script normalizes it to `traces/<table>.json` with the
   model source's SHA-256. `check.sh` re-exports and `cmp`s.
3. The Go test loads the table, fails on a digest mismatch, finds a shortest
   path to each state through the table's own accepted edges (which also
   proves every modelled state is reachable through the production API),
   then replays each row against the **real SQL store and real FSM**:

```go
loadPModelTable(t, "dispatchlane", "receipt_table.json", &table)
paths := pmodelSetupPaths("RNone", acceptedEdges(table))
for _, row := range table.Rows {
        r := newReceipt(store)
        for _, op := range paths[row.State] {
                r.apply(op)
        }
        dec, err := r.apply(row.Op)
        require.Equal(t, row.OK, err == nil)
        require.Equal(t, row.Decision, dec)
        require.Equal(t, row.Next, r.state())
        if err != nil {
                require.ErrorIs(t, err, rejectionFor(row))
        }
}
```

   A rejection for the wrong reason fails. Pin known divergences explicitly
   with a comment saying when to delete them (a store that validates only the
   next snapshot accepts phase changes the table forbids; unreachable today
   because every writer runs the FSM first).

A bridge to a toy Go simulator (neutrino's) checks the simulator, not the
code.

## 6. Mistakes the reviews caught

| Mistake | Rule |
|---|---|
| PROPERTY on a state predicate | INVARIANT for state predicates; the script rejects non-temporal PROPERTYs |
| A fixed version held only because the adversary never moved, or a slot cleared on restart | For each property that holds in a fix, a canary must show the fault or adversary fires there; ask what makes it hold and mutate that |
| No canaries | Every property has a canary config or mutation that must violate it; the script fails if it stops violating |
| Fault only in the combined scenario | Single-fault scenario per fault |
| Stale PlusCal translation checked | Retranslate a copy and `cmp` before any run |
| README coverage overstated | Derive coverage from the cfg |
| Replay against a toy simulator or a test copy | Replay only production; pin divergences |
| "No production caller" claimed without a cross-repo grep | Grep callers in every repo before writing it; re-derive agent-reported findings before filing |
| Generated artifacts drift | Every generated file has a staleness check (translation `cmp`, `gen --check`, table `cmp`, source digest in Go) |

## 7. What each tool found that the others did not

- **TLA+, two endpoints with crashes and fairness:** stuck activation (the
  finality signal only exists inside one call frame, so a crash after the
  commit wedges both ends), an unlocked close race, a reaper racing
  preparation, a post-PONR wedge, a hub reject that never aborts.
- **Asset TLA+:** a lease matched by outpoint only, so one submit consumes
  another client's lease; a default self-loop that drops a confirmation,
  contradicting its own comment; a rejection that survives an operator
  restart in the durable mailbox and leads to a co-signed spend of a freed
  VTXO; a lease cap that must count in-flight floats.
- **P, hub stores:** a transient failure stored as an idempotency key's final
  answer, so every retry replays it; a parked receipt with no resolver.
- **DST** (not this file) found an unowned committed funding transfer that
  the TLA call-deadline config only approximated.

## 8. Gotchas

- TLC needs Java 11+ (17 was used); macOS system Java may be 1.8. Use
  Homebrew `openjdk@17` and pass `JAVA=`.
- TLC resolves a config outside the module dir only when run from that dir
  with a relative module name.
- A trace ending in `Stuttering` means a state persists while every fair
  process is disabled: a liveness bug, or a missing WF/SF on a process that
  production does run. Check the fairness before filing.
- P: install the .NET 8 SDK, then `dotnet tool install --global P
  --version 3.0.4`; build with `p compile`, check with `p check <dll>
  --testcase <tc> --schedules N`;
  the checker DLL is under `PGenerated/PChecker/net8.0/`. Keep a trace
  compactor script.
- Shared remote boxes may lack Java, P and Lean; plan to run models locally.
- Expected-line counts drift as models grow; the count check in the script
  catches a lost line.
