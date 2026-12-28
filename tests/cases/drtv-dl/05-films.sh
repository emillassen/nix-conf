#!/usr/bin/env bash
# Films. They never appear in a playlist, so the cheap scan cannot see them and
# they are probed one request each instead; they carry no series/season/episode
# fields, so the one output template renders "Film (Year)//Film (Year).ext" and
# the empty component collapses; and their NFO is a <movie>, not an
# <episodedetails>.
. "${TESTS_DIR:?}/lib/harness.sh"
. "$TESTS_DIR/lib/drtv.sh"
test_init "drtv-dl: films"

drtv_init
film="https://www.dr.dk/drtv/program/bandekuppet_12345"
noyear="https://www.dr.dk/drtv/program/uden-aar_999"
drtv_video "$film" '{"id":"5001","ext":"mp4","title":"Bandekuppet","release_year":1968,
  "description":"Bossen & banden","release_timestamp":1700000000,"duration":5400,
  "thumbnails":[{"id":"poster","url":"https://img/bandekuppet.jpg"}]}'
drtv_video "$noyear" '{"id":"5002","ext":"mp4","title":"Uden År","description":"Ingen årstal"}'
printf 'https://img/bandekuppet.jpg\t200\tposter bytes\n' >>"$CURL_MAP"

lib="$DRTV_LIB"

# --- -n: one probe each, and the empty season component is not shown ----------
run_drtv -d "$lib" -n "$film" "$noyear"
assert_exit "-n exits 0" 0
assert_contains "the film is listed missing" "$STDOUT" "Bandekuppet (1968)/Bandekuppet (1968)"
assert_not_contains "without the empty path component" "$STDOUT" "(1968)//"
assert_contains "a film with no year keeps just its title" "$STDOUT" "Uden År/Uden År"
assert_contains "and the count is right" "$STDERR" "2 of 2 videos not on disk yet"
assert_eq "-n downloads nothing" 0 "$(find "$lib" -name '*.mp4' | grep -c '' || true)"

# --- the real run --------------------------------------------------------------
run_drtv -d "$lib" "$film" "$noyear"
assert_exit "exits 0" 0
assert_file_exists "the film lands one level up, as Jellyfin wants" \
  "$lib/Bandekuppet (1968)/Bandekuppet (1968).mp4"
assert_file_exists "with its .nfo" "$lib/Bandekuppet (1968)/Bandekuppet (1968).nfo"

nfo="$(cat "$lib/Bandekuppet (1968)/Bandekuppet (1968).nfo")"
assert_contains "a film is a movie, not an episode" "$nfo" "<movie>"
assert_not_contains "and carries no season" "$nfo" "<season>"
assert_contains "it has a year" "$nfo" "<year>1968</year>"
assert_contains "and a premiered date rather than an aired one" "$nfo" "<premiered>2023-11-14</premiered>"
assert_contains "the plot is escaped" "$nfo" "Bossen &amp; banden"
assert_contains "the runtime is whole minutes" "$nfo" "<runtime>90</runtime>"
assert_contains "and it is locked" "$nfo" "<lockdata>true</lockdata>"

assert_file_exists "DR's portrait poster is fetched for the film" \
  "$lib/Bandekuppet (1968)/poster.jpg"

nfo2="$(cat "$lib/Uden År/Uden År.nfo")"
assert_contains "a film with nothing but a title still gets an NFO" "$nfo2" "<movie>"
assert_contains "with that title" "$nfo2" "<title>Uden År</title>"
assert_not_contains "and no year element at all" "$nfo2" "<year>"
assert_not_contains "no premiered either" "$nfo2" "<premiered>"
assert_not_contains "and no runtime" "$nfo2" "<runtime>"
assert_file_missing "a film with no poster in its metadata gets none" "$lib/Uden År/poster.jpg"

# --- rerunning: the probe puts them in the archive ------------------------------
rm -f "$STUBLOG/ytdlp-events.log"
run_drtv -d "$lib" "$film" "$noyear"
assert_exit "the rerun exits 0" 0
assert_contains "both are recognised" "$STDERR" "2 of 2 rechecked videos already on disk"
assert_contains "the download run skips them" "$STDERR" "downloaded 0 file(s)"
# A film is unavoidably re-extracted once by the probe; what the archive buys is
# that the download pass does not extract it a second time.
assert_eq "two extractions, both in the probe" 2 "$(drtv_extractions)"

# --- -n without a DR login --------------------------------------------------------
# The probe's errors are not shown, so the one the user can act on has to be passed on
# instead of reading as a film DR took down.
drtv_init
export YTDLP_VIDEO_ERROR="DR login required: run yt-dlp --simulate"
run_drtv -d "$DRTV_LIB" -n "$film"
unset YTDLP_VIDEO_ERROR
assert_contains "-n says the login is missing" "$STDERR" "warning: DR login required: run yt-dlp"
assert_not_contains "and does not blame the film" "$STDERR" "gone from DR"
assert_exit "with nothing scanned it fails" 1

# A season beside it scans without a login; the list still lacks the film.
season="https://www.dr.dk/drtv/saeson/rolf-rotte_s10_7191"
ep="https://www.dr.dk/drtv/episode/rolf-rotte_ep1_1001"
drtv_child "$season" "$ep"
drtv_meta "$season" '{"series":"Rolf Rotte","season_number":10}'
drtv_video "$ep" '{"id":"1001","ext":"mp4","series":"Rolf Rotte","season_number":10,
  "episode_number":1,"episode":"En","title":"En"}'
export YTDLP_VIDEO_ERROR="DR login required: run drtv-dl"
run_drtv -d "$DRTV_LIB" -n "$season" "$film"
unset YTDLP_VIDEO_ERROR
assert_contains "the season is still listed" "$STDERR" "1 of 1 videos not on disk yet"
assert_exit "but an incomplete list is a failure" 1

# Any other failure is shown as it is, under the general warning.
export YTDLP_VIDEO_ERROR="Login failed: access_denied"
run_drtv -d "$DRTV_LIB" -n "$film"
unset YTDLP_VIDEO_ERROR
assert_contains "-n shows yt-dlp's own error" "$STDERR" "Login failed: access_denied"
