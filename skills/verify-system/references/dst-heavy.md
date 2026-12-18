# DST with heavy real dependencies

`/dst` covers the base method: seed format, synctest bubble, boundary faults,
invariants after every event, heal, double-run, blind recall, triage. This
file covers only what that skill does not, learned running a real lnd, a
real btcwallet, and embedded Taproot Assets engines inside one bubble across
three DSTs: two Lightning endpoints, the coordinator ("hub") alone, and an
asset operator. Read `/dst` first.

**When to depart from `/dst`.** `/dst` has the runner drive the subsystem's
handler directly and uses fast in-memory stores. Do that whenever you can.
Put real dependencies with their own goroutines and real stores in the
bubble only when the dependency cannot be driven handler by handler (a full
Lightning node) and the bugs you want live in its interaction with your
code. You give up throughput (seconds to minutes per seed instead of
thousands per second) and some determinism (section 3), so expect hundreds
of seeds per night on a big box, not millions.

## 1. Spike each dependency in the bubble alone

Before writing a swarm, put each heavy dependency in `synctest.Test` by
itself and drive its main flow once (for lnd: fund, pay, reestablish, coop
close; for a wallet: open over a no-chain source with fast scrypt). Then
list where its goroutines start and every escape to the real network or the
real clock. A dependency whose goroutines start outside a call, or that
dials out, either gets a config that disables that path or does not go in
the bubble. This took a day and saved weeks: every later stall had a known
origin.

## 2. The stall classes, and their fixes

A bubble only advances virtual time when every goroutine is durably blocked.
Anything else uses wall time while the virtual clock stands still. All
freezes seen in this campaign were one of these:

| Class | Example | Fix |
|---|---|---|
| Mutex wait | lnd's mailbox re-signals every 1 ms while the courier waits on a mutex held by `Switch.AddLink` | Patch the dependency (below) or never reach the contended path |
| Harness mutex across a virtual sleep | restart serialization held a `sync.Mutex` | Use a buffered channel created inside the bubble; a receive on it is a durable block |
| Strict-before expiry | an expiry watcher needs `now.Before(expiry)`; on a virtual clock `now == expiry` is common and it spins | Move the deadline out of reach (100-year invoices) |
| Production message storm | two endpoints answer each other forever | Count deliveries per message type in a virtual window; over a bound, record a `message storm` violation and drop that type for the window. This turned a stall into a filed bug |
| Contention on a per-object lock that ignores ctx | a second refresh waits for a whole coop close | Never overlap two operations the lock serializes; record it as a known limit |
| SQLite busy handler | see section 4 | single connection |

**Patching a dependency for the bubble.** `-overlay` cannot replace files in
GOMODCACHE. Copy the module, apply a unified diff with `patch --forward
--fuzz=0` (a version bump then fails loudly rather than building a stale
patch), key the copy by the patch checksum, and pass `-modfile` with a
`replace` to the copy. Swarm tests skip without the patch, and say so.
`-modfile` is also how to mutate a vendored submodule for recall or mutation
runs: editing the submodule directory does nothing if the build reads the
module cache.

**Freeze watchdog outside the bubble.** A goroutine started outside the
bubble watches wall time. After N seconds (90 s here) with no harness
progress it writes all goroutine stacks and per-link delivery counts to
`$TMPDIR/<dst>-freeze-<seed>.txt` and exits 3. Report freeze as its own
outcome next to pass, fail and slow; a freeze is a harness or dependency
finding, never a pass.

## 3. Determinism is weaker than the seed model suggests

Synctest orders time, not goroutines. Two things follow:

- **Key every random draw by identity, not by draw order.** Link delays fork
  the RNG by (link, message type, ordinal); lost replies by (method,
  idempotency key, attempt); payment faults by payment hash. A shared stream
  consumed in scheduling order makes a production race change every later
  draw, and the double-run fails for no reason.
- **Record only harness decisions in the transcript** and double-run that. A
  divergence then means production raced in a way that changed what the
  harness saw, which is a finding.
- Offset every harness sleep from the production timer grid (1 ns), and wait
  for the system under test to settle after each send. Without both, 1 seed
  in 75 failed the double-run in the hub DST; with them, 900 replayed exactly.
- Seed process-global randomness the production code uses (for example
  `uuid.SetRand` with a locked ChaCha8 when IDs feed into keys). Note any
  residual global state (a process-wide last-timestamp) as a known gap.
- Seeds are not comparable across harness versions once the keying changes;
  say so in results tables.

## 4. Storage inside the bubble

- After `synctest.Wait`, do not read a store once. On Darwin, modernc
  SQLite's busy sleep is a durable timer, so `Wait` can return before a save
  lands. Poll in 1 ms virtual slices with a bound.
- On Linux the same busy handler is a raw `nanosleep` syscall. It is not a
  Go timer, so every write contention costs 100 ms of wall time. One asset
  soak ran at 4.5% CPU for an hour before anyone looked. Check CPU% of a long
  run in its first minutes. Give each SQLite DB one connection so writers
  queue in `database/sql` instead of meeting the busy handler.
- A RAM-disk `TMPDIR` is the cheapest speed-up when fsync dominates.

## 5. Fakes are claims about production

Every reported DST bug that later turned out false came from a fake that
differed from production. Rules:

- Call production code from the fake wherever you can: the exported
  validator, the production constructor. A dev seam that hand-builds a
  production struct misses every field added later; call the constructor
  and override only what is unreachable, behind a build tag release builds
  never set.
- Wrap every method of the real interface and assert it at compile time
  (`var _ Iface = (*fake)(nil)`). Embedding the real object silently
  bypasses the fake for any method you forgot (crash hooks were skipped this
  way).
- Run a fake handler under the lifetime production uses (the server's ctx,
  `context.WithoutCancel`), not the caller's. A fake that journaled errors
  under the client's deadline manufactured lost-reply outcomes.
- A fault stronger than the production contract (redelivery after a
  receiver restart that production does not promise) produces false
  findings.
- Keep a numbered deviations list in the harness README. Every issue draft
  is checked against it, and the review question is always "which fake
  check does this finding depend on?"
- After fixing a fake, re-run the old failing seeds on the old harness with
  only that change applied, to learn which findings it had manufactured.

## 6. Heal and liveness, beyond `/dst`

- **Multi-stage heal is additive.** If stage 2 advances time further (mines
  past an expiry) and re-judges, it must keep stage 1's violations. A stage
  that overwrote the stuck list let an expiry guard close channels stuck for
  unrelated reasons, and the seed passed.
- **"Answered" means decoded.** A heal that counts any RPC response as an
  answer passes a server that keeps returning Unavailable. Treat retry-me
  statuses as unanswered.
- **Settled stores are not enough.** Also check parked durable-ingress lanes,
  link eligibility at both ends, and a call-count bound on retry loops.
- **Judge safety from ground truth**, not from the endpoint that may be the
  one that lost the news (an expiry invariant that read the client's
  snapshot fired only when the client had already recorded finality).

## 7. Prove each fault lands

After adding a fault, count where it landed. Two faults here never reached
their target: a store fault armed before a write that never happened, and a
kill op that fenced only sends and so never interrupted a handler. For a
path gated on time or height, compute the height it needs and compare it
with the fault ranges; the hub DST never mined a block while the hub was
down, so lnd's auto-fail of a held HTLC was unreachable until a fault was
added for it. When a harness change moves a count ("ambiguous rows 6 → 17"),
put the before and after in the commit message.

## 8. Excuses and known failures, tighter

- An excuse names its fault-mask precondition and an exact signature. Test it
  by checking that a nearby unrelated failure still fails with excuses on.
- One switch (`<DST>_NOEXCUSE=1`) turns every excuse off for blind recall and
  for verifying a fix.
- Pin one seed per excuse, and fail the suite if an excuse has no pinned
  seed. When a fix lands, its pinned seed passes blind and the test asks
  for it to move to the corpus.
- A known failure must explain **every** violation of its seed. Matching
  "contains any" hid new violations behind old ones.
- Match known failures on a fact the harness observed independently, not
  only on the failure message; the same message for another reason must
  still fail.
- Reverse check: a corpus seed that pins no known gap must hit none.

## 9. From 120 failing seeds to filed issues

1. Group failures by signature class (one example seed per class). 120 seeds
   became about 12 classes.
2. Map each class to an existing issue or a new candidate.
3. A second reader verifies every draft against production `origin/main`,
   not the DST branch, and asks the fake question above.
4. Reproduce review-generated candidates before filing; record the ones that
   do not reproduce as "not reproduced" in the README instead of dropping
   them.
5. Scan drafts for private context before filing in a public repo.

## 10. Keep the DST compiling

A DST behind a build tag stops compiling without anyone noticing. One here had not compiled for three
months because no job ran the tag. It needs: a per-PR job that builds and
runs it with the tag, `go build` and `go vet` with the tag (a test-package
compile can pass while a non-test file calls a `_test.go` helper), the tag in
the linter's `build-tags`, and a nightly soak that opens or comments on an
issue when it fails and closes it when it passes. If the swarm needs a patch
flag, the nightly must pass it, or it quietly runs only the vertical slice.
