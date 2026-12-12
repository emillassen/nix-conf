# Bash and tooling traps

Each of these cost a debugging round in a previous pass. Two of them were live
bugs in the scripts, not just test-writing mistakes. Add to the list whenever
something costs a round again.

## Parameter expansion

**`&` in the replacement half of `${var//pat/rep}` means "the matched text"** as
of bash 5.2, so `${s//&amp;/&}` is a no-op. Write `\&`. This was live in
standardebooks-dl: every title with an ampersand was filed under
`Dr. Jekyll &amp; Mr. Hyde`.

**Quotes are removed from the _pattern_ half** before matching, so
`${url//Format='png'/Format='jpg'}` looks for `Format=png` without the
apostrophes and never matches. Quote the whole side:
`${url//"Format='png'"/"Format='jpg'"}`. This was live in drtv-dl: every
replaced poster stayed a PNG under a `.jpg` name.

**A trailing slash makes a strip prefix match nothing.** `${x#"$dest"/}` with
`dest=lib/` looks for `lib//`. Build the prefix once, defensively:

```bash
dest_prefix="$dest"
while [[ "$dest_prefix" == */ ]]; do dest_prefix="${dest_prefix%/}"; done
dest_prefix="$dest_prefix/"
```

That form also survives `-d //` and leaves `/` as itself. Audit every strip in
all three scripts when touching this.

## Shell mechanics

**`$(run_flake_up_safe …)` throws the result away.** The run helpers set
`STATUS`, `STDOUT` and `STDERR` as globals; a command substitution runs them in a
subshell. Have a helper set a variable instead of printing one.

**A scenario script that reads stdin can only read it once.** Two successive
`grep -q` calls in a `sim_verdict` body: the first consumes everything, the
second sees an empty stream and the verdict is silently wrong. Start with
`combo="$(cat)"`.

**A scenario script that does _not_ read stdin used to SIGPIPE its writer**, and
under the stub's `pipefail` that inverted the verdict: `sim_check <<'EOF'` /
`exit 0` / `EOF` — the obvious way to write "everything passes" — made every
check fail. Worse, it was a race between the writer and the script's startup, so
a `printf` on the left won often enough to look fine while `combo_of` (which
shells out to jq) lost every time, and only `sim_check` appeared broken. The
`nix` stub now feeds all three scenario scripts through a file. Any new stub that
hands a payload to a case-supplied script should do the same rather than pipe it.

**A not-contains assertion passes on empty output.** A helper that silently
produced nothing - a python snippet whose fixture never arrived - turns every
`assert_not_contains "the secret is gone"` green. Start such a block with one
positive assertion that the helper produced something.

**`python3 - <<EOF` takes stdin for the program**, so a fixture piped into the
same call never arrives; pass the program with `-c`. And `-I` ignores
`PYTHONDONTWRITEBYTECODE`, so importing a module from a case writes
`__pycache__` next to it in the repo: add `-B`.

**`$(...)` strips trailing newlines**, so `assert_contains … "X"$'\n'` never
matches the last line of a capture. Compare `"${out##*$'\n'}"` instead.

**A heredoc that writes a stub cannot share its delimiter with one inside it.**
`cat >>case.sh <<'EOF'` around a case that itself does `cat >stub <<EOF` ends at
the inner `EOF`, and the rest runs in the calling shell. Use a distinct outer
delimiter.

**`flock FILE -c cmd` leaves the child holding the lock** after flock itself is
killed. A test that needs to hold a lock and let go of it: a subshell that opens
the fd, `flock`s it and `exec`s into `sleep`, so there is one pid to kill.

**A pty that `script` closes hangs up everything still on it**, which hides a
child the run under test leaked. Check for leftovers (a held lock, a live pid)
while the pty is still open - `script -qec "…; sleep 10"`.

**`find` in an interactive zsh here is bfs**, which rejects `-newermt '1 hour
ago'`; a script run by bash gets GNU find. Probe under `bash -c` before
concluding anything about a script's `find`.

**`grep -c` prints `0` and exits 1** on no match, so `grep -c … || echo 0`
prints "0\n0" and every numeric assertion against it fails confusingly. Count
with `awk` in helpers.

**A comment line beginning `# shellcheck …` is parsed as a directive**, even in
prose. `# shellcheck runs for those two scripts.` is an SC1073 error. Reword.

**Redirect `TMPDIR`, do not just clean up.** Programs under test make their own
scratch directories, and flake-up-safe keeps its on purpose whenever a run fails.
`test_init` points `TMPDIR` inside the case directory so all of it goes at once.

## Tooling

**`unzip`, `shellcheck` and `flock` are not on the interactive PATH here.** Use
`require_tool`, which falls back to `/nix/store/*-<tool>-*/bin/<tool>`. Never
skip a case for a missing tool: a skipped case reads as a pass, which is worse
than a red one.

**yt-dlp names its leftovers after the _final_ filename** — `Ep.mp4.part`,
`Ep.mp4.ytdl`, `Ep.f137.mp4` — which is exactly why `media_exists`'
single-token-extension rule works. A fixture named `Ep.part` tests nothing that
happens in reality.

**Real yt-dlp applies `--parse-metadata` before writing the info.json**, so the
sidecars see rewritten fields. A stub that writes the raw scenario object will
disagree with the script over every title.

**Command substitution mangles binary.** A curl stub that does
`body="$(cat file)"` cannot serve a zip. Copy the file through instead.

**`nix build -o` inside the repo creates a GC root.** Any `-o` goes in the
scratchpad. `tests/build-check.sh` already does this correctly; copy it rather
than improvising.

**prettier formats every Markdown file** (AGENTS.md, `docs/`, the `pkgs/*/README.md`) via the pre-commit hook, and `nix flake check`
discards a hook's auto-fix and only prints the diff. Run
`/nix/store/*prettier*/bin/prettier --write <file>` directly instead of
applying a printed diff by hand. The glob matches more than one store path, and
the extra ones are then passed to prettier as _files_ — the "No parser could be
inferred" lines that follow are that, not a failure to format. Read the
`<file> … (unchanged|Nms)` line for the real answer.

**The library's author directory is the _sanitized_ name.** A test that
pre-creates one to set its permissions has to spell it as `sanitize` leaves it —
`"Milne, A. A."` files under `Milne, A. A`, trailing period trimmed. Creating the
untrimmed spelling makes a directory the script never touches, and the case then
passes while testing nothing.

**A `$var` in a single-quoted jq filter is SC2016 at build time, not in the
suite.** The suite runs the fragment raw and never lints it, so a jq filter that
gains a `$name` (drtv-dl's `--arg rating`) passes every case and then fails
`./tests/build-check.sh`, where `writeShellApplication` runs shellcheck. Give
the assignment the same `# shellcheck disable=SC2016 # $x is a jq variable`
line `media_nfo` carries, and run build-check after any template edit.
