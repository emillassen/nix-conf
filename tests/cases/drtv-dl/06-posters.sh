#!/usr/bin/env bash
# DR fills the poster slot with one generic play-button placeholder for every
# show without portrait artwork — most of the children's series — and the
# playlist thumbnail download writes that placeholder over poster.jpg on every
# run. The real artwork for those shows is in the square/tile/wallpaper slots.
. "${TESTS_DIR:?}/lib/harness.sh"
. "$TESTS_DIR/lib/drtv.sh"
test_init "drtv-dl: posters"

drtv_init
season="https://www.dr.dk/drtv/saeson/rolf-rotte_s10_7191"
ep1="https://www.dr.dk/drtv/episode/rolf-rotte_ep1_1001"
ph="https://asset.dr-massive.com/img?ImageId='16099618'&Format='png'"
square="https://asset.dr-massive.com/img?ImageId='222'&Format='png'"
tile="https://asset.dr-massive.com/img?ImageId='333'&Format='png'"
wall="https://asset.dr-massive.com/img?ImageId='444'&Format='png'"

drtv_meta "$season" "$(jq -n --arg ph "$ph" --arg sq "$square" --arg ti "$tile" --arg wa "$wall" '
  {series:"Rolf Rotte", season_number:10, thumbnails:[
    {id:"wallpaper", url:$wa}, {id:"tile", url:$ti},
    {id:"poster", url:$ph}, {id:"square", url:$sq}]}')"
drtv_child "$season" "$ep1"
drtv_video "$ep1" '{"id":"1001","ext":"mp4","series":"Rolf Rotte","season_number":10,
  "episode_number":1,"episode":"En","title":"En"}'

# The replacement is asked for as a jpg, because the file keeps its .jpg name.
printf "%s\t200\tsquare artwork\n" "${square//Format=\'png\'/Format=\'jpg\'}" >>"$CURL_MAP"

lib="$DRTV_LIB"
run_drtv -d "$lib" "$season"
assert_exit "exits 0" 0

assert_contains "the placeholder is recognised and replaced" "$STDOUT" \
  "replaced placeholder poster"
assert_file_contains "with the square artwork, not the placeholder" \
  "$lib/Rolf Rotte/season10-poster.jpg" "square artwork"
assert_contains "asked for as a jpg" "$(stub_log curl-urls)" "Format='jpg'"
assert_not_contains "the png was never fetched" "$(stub_log curl-urls)" "ImageId='222'&Format='png'"
assert_not_contains "no warning about a poster it could not replace" "$STDERR" \
  "could not replace placeholder poster"
assert_not_contains "and neither was the tile" "$(stub_log curl-urls)" "ImageId='333'"

# Only a season playlist was processed, so its poster stands in for the series'.
assert_file_exists "the season poster is promoted to the series poster" "$lib/Rolf Rotte/poster.jpg"
assert_file_contains "and it is the replaced one" "$lib/Rolf Rotte/poster.jpg" "square artwork"
assert_file_exists "a season-only run still writes tvshow.nfo" "$lib/Rolf Rotte/tvshow.nfo"

# --- an existing series poster is not overwritten by a season one --------------
printf 'the real series poster\n' >"$lib/Rolf Rotte/poster.jpg"
run_drtv -d "$lib" "$season"
assert_file_contains "an existing poster stays" "$lib/Rolf Rotte/poster.jpg" \
  "the real series poster"

# --- a show with no thumbnails at all -------------------------------------------
drtv_init
s2="https://www.dr.dk/drtv/saeson/bar_s01_1"
e2="https://www.dr.dk/drtv/episode/bar_ep1_2"
drtv_meta "$s2" '{"series":"Bar","season_number":1}'
drtv_child "$s2" "$e2"
drtv_video "$e2" '{"id":"2","ext":"mp4","series":"Bar","season_number":1,
  "episode_number":1,"episode":"En","title":"En"}'
run_drtv -d "$DRTV_LIB" "$s2"
assert_exit "a show with no artwork still exits 0" 0
assert_file_exists "and its episode arrives" "$DRTV_LIB/Bar/Season 01/Bar - S01E01 - En.mp4"
assert_file_missing "with no poster invented" "$DRTV_LIB/Bar/poster.jpg"
assert_contains "and no warning about it" "$STDERR" "no warnings"

# --- an image URL that is not https is never fetched ------------------------------
# The info.json is read back from the library on a share. A file:// URL in it
# had curl copy a local file into poster.jpg there; a leading dash was an option.
drtv_init
s3="https://www.dr.dk/drtv/saeson/baz_s01_3"
e3="https://www.dr.dk/drtv/episode/baz_ep1_4"
drtv_meta "$s3" "$(jq -n --arg ph "$ph" '
  {series:"Baz", season_number:1, thumbnails:[
    {id:"poster", url:$ph}, {id:"square", url:"file:///etc/hostname"}]}')"
drtv_child "$s3" "$e3"
drtv_video "$e3" '{"id":"4","ext":"mp4","series":"Baz","season_number":1,
  "episode_number":1,"episode":"En","title":"En"}'
rm -f "$STUBLOG/curl-urls.log"
run_drtv -d "$DRTV_LIB" "$s3"
assert_exit "a show with a non-https image still exits 0" 0
assert_not_contains "the file:// URL never reaches curl" "$(stub_log curl-urls)" "file://"
assert_contains "and it is named in a warning" "$STDERR" "not https: file:///etc/hostname"
