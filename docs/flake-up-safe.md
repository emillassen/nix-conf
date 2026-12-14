# flake-up-safe

Behaviour and design of `scripts/flake-up-safe.sh`. Read it before changing the script; `tests/cases/flake-up-safe/` pins the claims made here.

`scripts/flake-up-safe.sh` keeps the lock as new as it can be while still building. It
takes the committed lock as a known-good baseline and tries all inputs at their tips; a
set that fails is split in half and each half retried on top of whatever has already been
accepted, so one culprit among eleven inputs costs about seven trials instead of eleven,
and an input that only breaks in combination with another is still caught (every trial is
"what we kept so far, plus this half" — there is no separate combine pass). The inputs
left behind are then bisected through their own history for the newest revision that does
build, and pinned with `nix flake lock --override-input` — which moves only `locked`, so a
later plain `nix flake update` still follows the branch. The pin is read back out of the
lock afterwards, because `--override-input` implying `--no-write-lock-file` has been
proposed upstream more than once and every verdict after it would silently be a verdict on
the unpinned lock. `--no-bisect` settles for baseline-or-tip instead.

Where the bisect's candidates come from depends on the input. For a **nixpkgs input that
tracks a channel** they are the channel's own releases, listed from the `nix-releases` S3
bucket (`?prefix=nixos/unstable/&delimiter=/`, paged at 1000 keys; the directory names carry a
short rev and a serial, and the full rev comes from each release's `git-revision` file).
The listing starts at a `marker`, since `nixos/unstable/` holds a decade of releases: for a
stable channel that marker is exact (every `nixos-25.05.*` release names its own channel),
and only for a rolling channel is it guessed from the tip's calendar year, whose version
number the name tracks. Guessing for a stable channel too used to skip its whole listing
once the channel was over a year old, silently dropping the run back to a commit search.
That matters because the branch's git history is mostly master commits the channel never
pointed at, and only a channel bump has passed Hydra's `tested` job — bisecting to an
arbitrary commit would lock in a revision cache.nixos.org has barely built, i.e. a local
rebuild of the world. The bucket lists lexicographically, which is _not_ chronological
(`nixos-26.05.889` sorts after `nixos-26.05.7675`), so ordering comes from the serial in
the name, which is a commit count and only goes up. A listing that cannot be fetched
leaves the input unsearched (reported as unresolved) rather than dropping it to a commit
search: an empty list used to read as "the tip is not a published release". Everything
else falls back to one candidate per day, newest first, from the day before the tip back
to the baseline's own calendar day (compared as days, not timestamps — the baseline's
day has commits newer than the baseline whenever the tip's time of day is earlier than
the baseline's), resolved through the GitHub API (`gh`, else curl) against
the **tip's own history** rather than the branch, so a branch moving mid-run cannot change
what is being searched. A search in which every one of those lookups failed reports that
it could not resolve anything, distinctly from "nothing newer builds": an unreachable or
rate-limited GitHub is not a verdict on the input, and nothing was built for it. Index 0
of either list is the tip itself: it was rejected on top of a smaller set of updates than
the one now in force, so it is worth re-testing, and if nothing changed since, the `.drv`
cache answers for free.

The search itself walks newest-first and checks the first `--linear` candidates (default 7)
**one at a time**, then starts doubling its stride and binary-searches the bracket that
straddles the boundary. `--linear N` means exactly N candidates, counted in probes made:
counting the index reached instead left the stride at 1 for one step longer than asked, so
the prefix was N+1 and `--linear 0` still checked two, with no way to ask for no prefix at
all (`tests/cases/flake-up-safe/11-linear-walk-table.sh` pins the whole walk). The linear
prefix needs no assumptions — everything newer has been tried and failed, so the first
candidate that builds is provably the newest that does. That holds for every candidate
that could be resolved: one whose lookup failed is walked past (there is nothing to
build) but not counted as a failure, and a result with an unresolved candidate newer
than it says so instead of claiming to be the newest. Only
the skipping part assumes the boundary is monotone, and that assumption is genuinely
breakable: a window can read bad-good-bad-good from the tip backwards when one breakage was
fixed and another introduced, and a pure doubling search then lands on the older good
stretch. Measured on a synthetic window of exactly that shape — the tip broken, one day
back good, days 2–23 broken, day 24 and older good again — the default finds the true
newest in 3 builds while `--linear 0` settles 23 days further back and pays 10
(`tests/cases/flake-up-safe/12-linear-prefix-pays.sh` is that window). The prefix is
where a build still buys a day of freshness worth having; past it, the cap matters more
(nothing-works over a 60-candidate window costs ~15 builds instead of 60). A result that
comes out no newer than the baseline is discarded rather than pinned — the check is on
`lastModified` and not just on revision equality, because a channel list runs past the
baseline entirely when the baseline is not itself a published release.

Trials are keyed on the target's `.drv` path, so an input that does not reach the target
costs no build at all, and the composed result is built once more before it is written.
Composed locks are cached by recipe, verdicts by revision (per input — two inputs tracking
one repository can meet the same revision under different pins) as well as by `.drv`. A
build, an evaluation, a `-k` flake check and a `nix flake update` that fail on a network
error are each retried once rather than being recorded as a broken revision — a dropped
packet while resolving an input says nothing about the input and is not worth throwing a
multi-hour run away for; one that fails because the disk filled up aborts the run instead
of blaming the inputs, and so does a lock that cannot be copied into place. Composition does
not `--refresh`, so it answers out of nix's `tarball-ttl` cache and a run longer than that
hour can see a tip move under it; anything that drifts is pinned back to the revision the
run recorded at the start, or two trials both saying "at its tip" would be testing two
different things. Reading the lock walks a `follows` path in `root.inputs` (`["a","b"]` =
root's input a, then that node's input b) rather than taking its last element, which names
the right node only by coincidence — and llm-agents deliberately carrying its own nixpkgs
node is exactly where the coincidence fails. The working tree's `flake.lock` is backed up
before the first nix command (host discovery's `nix eval` included, which also gets
`--no-write-lock-file`) and restored on any failure, Ctrl-C, SIGTERM or SIGHUP; nix runs
in the background and is waited for (under `-v` too, with `tee` reading a FIFO), so a
signal is acted on at once and stops the nix that is running instead of leaving it
building. A signal during the closing report, once the result is verified and written,
leaves that result in place and says so. An flock on the flake directory refuses
a second run against the same checkout (fd 8, closed for every nix the run starts so no
child can outlive it holding the lock). The run ends with `nix store diff-closures` against the
baseline, so the result is reported in packages
and not only in revisions. `-f DIR` picks the flake (default: the script's own repo, else
`$NH_FLAKE`, else the first `flake.nix` at or above `$PWD`), `-i NAME` restricts the search
to one input, `-v` streams nix's own output instead of a progress line. `-d N` is a count
of candidates, not a span of days — a candidate is a day for a commit search and a release
for a channel, and a rolling channel publishes several a day. `-t ATTR` (or `.#ATTR`, always this flake's) names the build
outright and is refused alongside `-H`.
