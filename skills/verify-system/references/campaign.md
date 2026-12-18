# Running a verification campaign

How one campaign (Lightning channels over an off-chain protocol, plus
asset transfers; client, coordinator and operator in four repos) was
coordinated: five parallel workstreams, about 40 issues, two fix rounds,
~60 PRs.

## Roles

- **Coordinator** (the main session, top tier): writes briefs, reviews,
  verifies every agent claim, files issues, stacks PRs, talks to the user.
  It never trusts a report: it re-runs the targeted test, checks signatures,
  scans for private references, and greps the claimed lines.
- **Workers**: a cheaper tier by default; the top tier at high effort for
  hard work (a model whose design is open, a subtle concurrency fix, a
  review). One worktree and one branch per worker. Workers never push.
- **Reviewer**: one fresh top-tier pass per stack (`/advisor-review`), then
  re-verification through the same reviewer, not a cold re-run.

## Briefs

One common brief every worker reads, plus a short per-workstream brief.
The common brief carries:

- what is being verified and the reading order (architecture doc first,
  per-subsystem reader notes as leads to verify, the prior-art survey);
- the goal: find bugs that only appear after months of runtime, judged by
  blind recall of the filed gaps;
- rules: own worktree only, signed atomic commits in the repo's format, no
  attribution, never change production to make a test pass, write bugs up
  with a seed or trace, revert-for-recall never committed, repo formatter
  and linter before every commit, no interactive questions (take the
  easiest-to-undo option and report it);
- where heavy runs go (a shared box: `nice`, process cap, scratch dir; which
  toolchains it lacks);
- the report format: at most ~60 lines with branch, commits, how to run,
  results with classification and evidence, recall table, what is not done.

## Phases

1. **Architecture doc** (`/arch-doc`) and per-subsystem reader notes. The
   models and harnesses are built from these.
2. **Verify gap claims before filing them.** File each verified gap as an
   issue: these are the recall targets. A doc's gap list had one wrong claim.
3. **Workstreams in parallel**: Lean, TLA+, P, one DST per side. Each has
   exit criteria a fresh session can check (`lake build` exits 0, every
   expected line matches, the swarm finds issue N blind).
4. **Review each branch**, triage every counterexample and failing seed,
   file production bugs (verified against `origin/main`, second reader,
   privacy scan for public repos).
5. **Fix phase.** One worker per fix cluster, stacked PRs (`gh stack`),
   each fix with a test that fails without it. Before pushing a behaviour
   change, run the end-to-end itests against it (`go.mod` replace of the
   changed module): fakes do not run derived actions inline, and one fix
   that passed every unit test would have broken every live open.
6. **Fold model updates after the fixes merge** (Lean divergences, TLA
   expected flips), since the model checks the Go on `main`.
7. **Flake fixes** found along the way: prefer `testing/synctest` for
   time-dependent tests over longer timeouts; shard slow suites instead of
   raising their limit.

## Stacking and pushing

- With a stacking extension such as `gh stack` (a `gh` extension, not core):
  `gh stack link <existing PR numbers> <new branches>` extends a stack.
  `submit` or `init` without explicit branches creates an empty `-base`
  branch; deleting it moves the PR to the default branch, and the tool will
  not change a stacked PR's base.
- Before every push: the repo formatter folded **per commit** (each PR is
  checked on its own diff), linter, commit-message lint, every commit signed
  (`git log --format='%G? %h'`). Re-sign with
  `git rebase -S --update-refs --committer-date-is-author-date <base>`.
- Force-push with a lease naming the remote SHA.
- Public repos: scan messages and added lines for private names before push.

## Record keeping

Keep `.notes/` (`/session-log`): plan with exit criteria, a notebook with
every decision and discovery, hazards that cost time, and a handoff. A
campaign of this size crosses several context compactions.

## Hazards worth stating up front

- The build cache can fill the disk during itest loops; check `df` first.
- A DST behind a build tag stops compiling unless CI runs the tag.
- Agents skip the formatter; check before stacking.
- Report numbers only as the tools printed them.
