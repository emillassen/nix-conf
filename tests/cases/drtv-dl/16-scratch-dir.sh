#!/usr/bin/env bash
# -t: yt-dlp works on local disk and only the finished video is moved into the
# library, which on a network share saves rewriting it there once per step. The
# move is a copy, not atomic, so a run killed during it leaves a cut-short video
# at its final name; the next run with -t notices, from the source still in the
# work directory, and fetches that video again.
. "${TESTS_DIR:?}/lib/harness.sh"
. "$TESTS_DIR/lib/drtv.sh"
test_init "drtv-dl: working in a scratch directory (-t)"

drtv_init
season="https://www.dr.dk/drtv/saeson/rolf-rotte_s10_7191"
ep1="https://www.dr.dk/drtv/episode/rolf-rotte_regnvejrsdagen_1001"
ep2="https://www.dr.dk/drtv/episode/rolf-rotte_sneboldkampen_1002"
drtv_meta "$season" '{"series":"Rolf Rotte","season_number":10}'
drtv_child "$season" "$ep1"
drtv_child "$season" "$ep2"
drtv_video "$ep1" '{"id":"1001","ext":"mp4","series":"Rolf Rotte","season_number":10,
  "episode_number":1,"episode":"Regnvejrsdagen","title":"Regnvejrsdagen",
  "thumbnails":[{"id":"tile","url":"https://img/ep1.jpg"}]}'
drtv_video "$ep2" '{"id":"1002","ext":"mp4","series":"Rolf Rotte","season_number":10,
  "episode_number":2,"episode":"Sneboldkampen","title":"Sneboldkampen"}'

scratch="$TMP/scratch"
d="$DRTV_LIB/Rolf Rotte/Season 10"
e1="Rolf Rotte - S10E01 - Regnvejrsdagen"
e2="Rolf Rotte - S10E02 - Sneboldkampen"

run_drtv -d "$DRTV_LIB" -t "$scratch" "$season"
assert_exit "exits 0" 0
assert_file_exists "the episode lands in the library" "$d/$e1.mp4"
assert_file_exists "with its .nfo" "$d/$e1.nfo"
assert_file_exists "and its thumb" "$d/$e1-thumb.jpg"
assert_eq "yt-dlp wrote both videos under the scratch directory first" 2 \
  "$(grep -c "^$scratch/drtv-dl-[0-9a-f]*/Rolf Rotte/Season 10/" "$STUBLOG/ytdlp-temp.log" || true)"
assert_contains "it was told the library is home" "$(cat "$STUBLOG/yt-dlp.log")" "--paths home:$DRTV_LIB"
assert_contains "each arrival is checked and announced" "$STDOUT" "[2/2] finished: Rolf Rotte/Season 10/$e2.mp4"
assert_contains "the summary counts both" "$STDERR" "downloaded 2 file(s)"

# --- a move cut short ---------------------------------------------------------------
# Episode 1's copy into the library stopped halfway; episode 2's copy finished but
# its source was not deleted yet. Only the first is fetched again.
work="$(echo "$scratch"/drtv-dl-*)"
mkdir -p "$work/Rolf Rotte/Season 10"
cp "$d/$e1.mp4" "$d/$e2.mp4" "$work/Rolf Rotte/Season 10/"
printf 'vid' >"$d/$e1.mp4"
: >"$work/Rolf Rotte/Season 10/$e1.f5666.mp4.part"

# -n changes nothing, so it leaves the evidence alone
run_drtv -d "$DRTV_LIB" -t "$scratch" -n "$season"
assert_file_exists "-n leaves the work directory as it was" "$work/Rolf Rotte/Season 10/$e1.mp4"

rm -f "$STUBLOG/ytdlp-events.log"
run_drtv -d "$DRTV_LIB" -t "$scratch" "$season"
assert_exit "the next run exits 0" 0
assert_contains "it says what it removed" "$STDERR" \
  "removed Rolf Rotte/Season 10/$e1.mp4: its move into the library was cut short; downloading it again"
assert_contains "and downloads that one again" "$(drtv_events)" "extract $ep1"
assert_eq "whole this time" "video bytes for 1001" "$(cat "$d/$e1.mp4")"
assert_not_contains "a finished copy stays" "$(drtv_events)" "extract $ep2"
assert_eq "the work directory holds no files afterwards" 0 "$(find "$work" -type f | grep -c '' || true)"

# --- a cut-short copy that cannot be removed ---------------------------------------
# The share refuses the delete (read-only, or gone for a moment). The source in the
# work directory is then the only complete copy, so it stays, and so does
# everything else: the run stops rather than leave a truncated video that every
# later run would take for downloaded.
mkdir -p "$work/Rolf Rotte/Season 10"
cp "$d/$e1.mp4" "$work/Rolf Rotte/Season 10/"
printf 'vid' >"$d/$e1.mp4"
chmod a-w "$d"
rm -f "$STUBLOG/ytdlp-events.log"
run_drtv -d "$DRTV_LIB" -t "$scratch" "$season"
chmod u+w "$d"
assert_exit "the run fails" 1
assert_contains "it says which one it could not remove" "$STDERR" \
  "could not remove Rolf Rotte/Season 10/$e1.mp4, whose move into the library was cut short"
assert_contains "and why it stopped" "$STDERR" "holds the only complete copy"
assert_eq "the complete source is kept" "video bytes for 1001" \
  "$(cat "$work/Rolf Rotte/Season 10/$e1.mp4")"
assert_eq "the library copy is as it was" "vid" "$(cat "$d/$e1.mp4")"
assert_not_contains "nothing is downloaded" "$(drtv_events)" "extract"

# Once the share takes writes again, the next run recovers as usual.
run_drtv -d "$DRTV_LIB" -t "$scratch" "$season"
assert_exit "the run after that exits 0" 0
assert_eq "and the video is whole again" "video bytes for 1001" "$(cat "$d/$e1.mp4")"

# --- a second run on the same library and -t ----------------------------------------
# It used to empty the first run's work directory under it, and could take a video
# still being copied into the library for one cut short. The work directory is
# locked for the run now, so the second refuses before touching anything.
mkdir -p "$work/Rolf Rotte/Season 10"
printf 'in progress' >"$work/Rolf Rotte/Season 10/$e1.mp4"
rm -f "$STUBLOG/ytdlp-events.log"
# The case's own shell stands in for the first run: a lock taken through a
# descriptor of its own conflicts with the one drtv-dl opens.
exec 7<"$work"
flock -n 7 || fail "harness: could not take the work directory's lock"
run_drtv -d "$DRTV_LIB" -t "$scratch" "$season"
exec 7<&-
assert_exit "a second run on the same work directory is refused" 1
assert_contains "and says why" "$STDERR" "another drtv-dl is downloading into this library"
assert_eq "the first run's work is left alone" "in progress" \
  "$(cat "$work/Rolf Rotte/Season 10/$e1.mp4")"
assert_eq "and so is the library" "video bytes for 1001" "$(cat "$d/$e1.mp4")"
assert_not_contains "nothing is downloaded" "$(drtv_events)" "extract"
rm -f "$work/Rolf Rotte/Season 10/$e1.mp4"

# --- a work directory someone else made ------------------------------------------
# The name is predictable, and -t is often /tmp. A symlink planted at it is not
# followed (nor is a directory another user owns, which a case cannot make).
s2="$TMP/scratch2"
mkdir -p "$s2" "$TMP/elsewhere"
ln -s "$TMP/elsewhere" "$s2/${work##*/}"
run_drtv -d "$DRTV_LIB" -t "$s2" "$season"
assert_exit "a symlinked work directory is refused" 1
assert_contains "and says so" "$STDERR" "is not a directory of your own"
assert_eq "nothing was written through it" 0 "$(find "$TMP/elsewhere" -mindepth 1 | grep -c '' || true)"

# --- without -t ---------------------------------------------------------------------
run_drtv -d "$DRTV_LIB" "$season"
assert_not_contains "no --paths without -t" "$(tail -n 1 "$STUBLOG/yt-dlp.log")" "--paths"
