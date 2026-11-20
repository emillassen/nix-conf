#!/usr/bin/env bash
# Each video's NFO is in place before the video itself appears. Jellyfin adds a
# video the moment its file shows up and reads the NFO beside it only then; one
# written afterwards (by the pass at the end of the run) is never read, and the
# episode keeps its file name for a title and no description, for good, since
# <lockdata> then stops every refresh. The yt-dlp stub records what was beside
# each video when it was written, which is exactly what Jellyfin would see.
. "${TESTS_DIR:?}/lib/harness.sh"
. "$TESTS_DIR/lib/drtv.sh"
test_init "drtv-dl: the NFO arrives before the video"

drtv_init
season="https://www.dr.dk/drtv/saeson/rolf-rotte_s02_8001"
ep1="https://www.dr.dk/drtv/episode/rolf-rotte_paa-loftet_8002"
ep2="https://www.dr.dk/drtv/episode/rolf-rotte_i-haven_8003"
film="https://www.dr.dk/drtv/program/bandekuppet_8004"
drtv_meta "$season" '{"series":"Rolf Rotte","season_number":2}'
drtv_child "$season" "$ep1"
drtv_child "$season" "$ep2"
drtv_video "$ep1" '{"id":"8002","ext":"mp4","series":"Rolf Rotte","season_number":2,
  "episode_number":1,"episode":"På loftet","title":"På loftet","description":"Rolf finder en kiste"}'
drtv_video "$ep2" '{"id":"8003","ext":"mp4","series":"Rolf Rotte","season_number":2,
  "episode_number":2,"episode":"I haven","title":"I haven","description":"Rolf graver. Udløber: 12. nov 2026"}'
drtv_video "$film" '{"id":"8004","ext":"mp4","title":"Bandekuppet","release_year":1999,
  "description":"Udløber: 4. jun 2027"}'
lib="$DRTV_LIB"
printf '# rating: G\n%s\n%s\n' "$season" "$film" >"$lib/drtv-series.txt"

RUN_CWD="$lib" run_drtv
RUN_CWD=""
assert_exit "exits 0" 0
landed="$(cat "$STUBLOG/ytdlp-landed.log")"
assert_eq "three videos land" 3 "$(grep -c '' <<<"$landed")"
assert_not_contains "none of them without its NFO" "$landed" "without-nfo"

d="$lib/Rolf Rotte/Season 02"
nfo="$(cat "$d/Rolf Rotte - S02E01 - På loftet.nfo")"
assert_contains "the early NFO is the real one: the title" "$nfo" "<title>På loftet</title>"
assert_contains "the description" "$nfo" "<plot>Rolf finder en kiste</plot>"
assert_contains "the library's rating" "$nfo" "<customrating>G</customrating>"
assert_contains "and the lock" "$nfo" "<lockdata>true</lockdata>"
assert_file_contains "a film's NFO is a <movie> from the start" \
  "$lib/Bandekuppet (1999)/Bandekuppet (1999).nfo" "<movie>"
# DR ends its descriptions with when the video leaves DRTV; a kept library has
# no use for that, and a description that was only that is no plot at all.
assert_file_contains "the expiry note is cut from a description" \
  "$d/Rolf Rotte - S02E02 - I haven.nfo" "<plot>Rolf graver.</plot>"
assert_not_contains "nothing of it is left" "$(cat "$d/Rolf Rotte - S02E02 - I haven.nfo")" "Udløber"
assert_not_contains "a description that was only the note becomes no plot" \
  "$(cat "$lib/Bandekuppet (1999)/Bandekuppet (1999).nfo")" "<plot>"
assert_eq "no info.json outlives the run" 0 "$(find "$lib" -name '*.info.json' | grep -c '' || true)"
assert_eq "and no NFO is left half-written" 0 "$(find "$lib" -name '*.nfo.tmp' | grep -c '' || true)"
assert_contains "the hook runs before each download" "$(stub_log yt-dlp)" "before_dl:"

# --- another site's video gets no NFO from the hook ------------------------------
# Passthrough URLs reach the same yt-dlp run; their jsons are not DR's to turn
# into NFOs, here no more than in the pass at the end.
drtv_init
other="https://example.com/watch/42"
drtv_video "$other" '{"id":"42","ext":"mp4","title":"Something else","extractor_key":"Generic"}'
run_drtv -d "$DRTV_LIB" "$other"
assert_contains "it lands without an NFO" "$(cat "$STUBLOG/ytdlp-landed.log")" "without-nfo"
assert_eq "and none is written for it" 0 "$(find "$DRTV_LIB" -name '*.nfo' | grep -c '' || true)"

# --- DR cuts descriptions short, sometimes in the middle of the note --------------
drtv_init
s3="https://www.dr.dk/drtv/saeson/rolf-rotte_s03_8101"
drtv_meta "$s3" '{"series":"Rolf Rotte","season_number":3}'
n=0
for desc in "Rolf sover. Udløber: 3. jan 20" "Rolf vågner. Udløber" "Rolf spiser. Udløber:"; do
  n=$((n + 1))
  u="https://www.dr.dk/drtv/episode/rolf-rotte_afsnit-${n}_810${n}"
  drtv_child "$s3" "$u"
  drtv_video "$u" "$(jq -nc --arg d "$desc" --argjson n "$n" '{id: "810\($n)", ext: "mp4",
    series: "Rolf Rotte", season_number: 3, episode_number: $n, episode: "Afsnit \($n)",
    title: "Afsnit \($n)", description: $d}')"
done
run_drtv -d "$DRTV_LIB" "$s3"
plots="$(cat "$DRTV_LIB/Rolf Rotte/Season 03/"*.nfo)"
assert_not_contains "no part of a cut-off note survives" "$plots" "Udløber"
assert_contains "the date cut short goes" "$plots" "<plot>Rolf sover.</plot>"
assert_contains "so does the bare word" "$plots" "<plot>Rolf vågner.</plot>"
assert_contains "and the word with its colon" "$plots" "<plot>Rolf spiser.</plot>"

# --- generic texts are not episode descriptions ----------------------------------
# DR often gives every episode the series description (sometimes behind the
# episode's own title), a stock phrase, or one blurb repeated through the
# series. None of that describes the episode, so it gets no plot; what is the
# episode's own stays.
drtv_init
serie="https://www.dr.dk/drtv/serie/rolf-rotte_8200"
s1="https://www.dr.dk/drtv/saeson/rolf-rotte_s01_8201"
blurb="Rolf og vennerne oplever en masse sammen i den store by"
drtv_meta "$serie" "$(jq -nc --arg d "$blurb" '{series: "Rolf Rotte", description: $d}')"
drtv_meta "$s1" '{"series":"Rolf Rotte","season_number":1}'
drtv_child "$serie" "$s1"
n=0
for desc in "$blurb" "Kapitel 1 + Kapitel 2
$blurb" "Tegnefilm med dansk tale" "Tegnefilmserie med dansk tale. $blurb" \
  "Et fælles blurb for hele serien" "Et fælles blurb for hele serien" "Rolf finder en skat"; do
  n=$((n + 1))
  u="https://www.dr.dk/drtv/episode/rolf-rotte_afsnit-${n}_820${n}"
  drtv_child "$s1" "$u"
  drtv_video "$u" "$(jq -nc --arg d "$desc" --argjson n "$n" '{id: "820\($n)", ext: "mp4",
    series: "Rolf Rotte", season_number: 1, episode_number: $n, episode: "Afsnit \($n)",
    title: "Afsnit \($n)", description: $d}')"
done
run_drtv -d "$DRTV_LIB" "$serie"
assert_exit "exits 0" 0
e="$DRTV_LIB/Rolf Rotte/Season 01/Rolf Rotte - S01E0"
assert_not_contains "the series description alone is no episode plot" "$(cat "${e}1 - Afsnit 1.nfo")" "<plot>"
assert_file_contains "behind the episode's own words, only those stay" "${e}2 - Afsnit 2.nfo" \
  "<plot>Kapitel 1 + Kapitel 2</plot>"
assert_not_contains "a stock phrase alone is no plot" "$(cat "${e}3 - Afsnit 3.nfo")" "<plot>"
assert_not_contains "nor a stock phrase before the series description" "$(cat "${e}4 - Afsnit 4.nfo")" "<plot>"
assert_file_contains "the first episode with a repeated blurb still has it" "${e}5 - Afsnit 5.nfo" \
  "<plot>Et fælles blurb for hele serien</plot>"
assert_not_contains "the next one with the same text does not" "$(cat "${e}6 - Afsnit 6.nfo")" "<plot>"
assert_file_contains "an episode's own description stays" "${e}7 - Afsnit 7.nfo" "<plot>Rolf finder en skat</plot>"
assert_contains "and the series keeps its description" "$(cat "$DRTV_LIB/Rolf Rotte/tvshow.nfo")" "<plot>$blurb</plot>"
landed="$(cat "$STUBLOG/ytdlp-landed.log")"
assert_not_contains "every NFO was in place before its video" "$landed" "without-nfo"
