#!/usr/bin/env bash
# DR renumbers a season now and then. The number is part of the file name, so every
# renumbered episode used to be downloaded again beside its old copy. It is renamed
# instead, but only when DR's episode ID, in the URL inside the
# video, says it is the same episode.
. "${TESTS_DIR:?}/lib/harness.sh"
. "$TESTS_DIR/lib/drtv.sh"
test_init "drtv-dl: episodes DR has renumbered"

season="https://www.dr.dk/drtv/saeson/sange_1"
ep="https://www.dr.dk/drtv/episode/sange_"
d=""

# add NUMBER TITLE ID: what DR lists
add() {
  drtv_child "$season" "$ep$3"
  drtv_video "$ep$3" "$(jq -nc --argjson n "$1" --arg t "$2" --arg i "$3" \
    '{id:$i,ext:"mp4",series:"Sange",season_number:1,episode_number:$n,episode:$t,title:$t}')"
}
# have NUMBER TITLE ID: a video on disk, downloaded from the episode with that ID
have() {
  printf 'video %s\ncomment: %s%s\n' "$3" "$ep" "$3" >"$d/Sange - S01E$1 - $2.mp4"
  printf '<episodedetails>\n  <episode>%d</episode>\n  <plot>Plot %s</plot>\n  <customrating>OLD</customrating>\n</episodedetails>\n' \
    "$((10#$1))" "$3" >"$d/Sange - S01E$1 - $2.nfo"
  printf 'thumb %s\n' "$3" >"$d/Sange - S01E$1 - $2-thumb.jpg"
}
setup() {
  drtv_init
  drtv_meta "$season" '{"series":"Sange","season_number":1}'
  d="$DRTV_LIB/Sange/Season 01"
  mkdir -p "$d"
}
downloads() { stub_lines="$(cat "$STUBLOG/ytdlp-downloads.log" 2>/dev/null || true)"; grep -c . <<<"$stub_lines" || true; }
video_of() { head -n 1 "$d/Sange - S01E$1.mp4" 2>/dev/null || echo none; }

# --- a shifted season: 1 and 2 became 2 and 3, and a new song took 1 -----------------
setup
add 1 "Ny [sang]" 900
add 2 "Farvel" 101
add 3 "Kom, og leg" 102
have 01 "Farvel" 101
have 02 "Kom, og leg" 102
printf 'subs\n' >"$d/Sange - S01E01 - Farvel.da.srt"
printf 'video of its own\n' >"$d/Sange - S01E01 - Farvel.Live.mp4"
printf 'its subs\n' >"$d/Sange - S01E01 - Farvel.Live.srt"
printf '# rating: A&B\n' >"$DRTV_LIB/drtv-series.txt"

run_drtv -d "$DRTV_LIB" -n "$season"
assert_exit "-n exits 0" 0
assert_contains "-n says what would be renamed" "$STDERR" \
  "an ordinary run renames it to Sange - S01E02 - Farvel"
assert_contains "and lists only the new song as missing" "$STDERR" "1 of 3 videos not on disk yet"
assert_eq "-n renames nothing" "video 101" "$(video_of "01 - Farvel")"

run_drtv -d "$DRTV_LIB" "$season"
assert_exit "exits 0" 0
assert_eq "the video is the old one" "video 101" "$(video_of "02 - Farvel")"
assert_eq "so is the other" "video 102" "$(video_of "03 - Kom, og leg")"
assert_eq "the thumbnail came along" "thumb 101" "$(cat "$d/Sange - S01E02 - Farvel-thumb.jpg")"
assert_file_exists "so did the subtitles" "$d/Sange - S01E02 - Farvel.da.srt"
nfo="$(cat "$d/Sange - S01E02 - Farvel.nfo")"
assert_contains "the NFO has the new number" "$nfo" "<episode>2</episode>"
assert_contains "and keeps its plot" "$nfo" "<plot>Plot 101</plot>"
assert_contains "and has the library's rating, escaped" "$nfo" "<customrating>A&amp;B</customrating>"
assert_not_contains "in place of the old one" "$nfo" "OLD"
assert_file_exists "another video's subtitles stay with it" "$d/Sange - S01E01 - Farvel.Live.srt"
rm "$d/Sange - S01E01 - Farvel.Live."*
assert_eq "nothing is left under the old names" 0 \
  "$(find "$d" -name '*S01E01 - Farvel*' -o -name '*S01E02 - Kom*' -o -name '.renumber.*' | grep -c '' || true)"
assert_eq "only the new song is downloaded" 1 "$(downloads)"

rm -f "$STUBLOG/ytdlp-downloads.log"
run_drtv -d "$DRTV_LIB" "$season"
assert_contains "the next run finds everything" "$STDERR" "3 of 3 episodes already on disk"
assert_not_contains "and renames nothing more" "$STDERR" "renumbered"

# --- one title for every episode, some rotated out --------------------------------------
# The old 1 is gone from DR and 3 is new: only 2, now 5, is on disk.
setup
add 3 "Sange" 103
add 5 "Sange" 102
have 01 "Sange" 101
have 02 "Sange" 102
run_drtv -d "$DRTV_LIB" "$season"
assert_eq "the ID tells which one was renumbered" "video 102" "$(video_of "05 - Sange")"
assert_eq "the one DR dropped stays" "video 101" "$(video_of "01 - Sange")"
assert_eq "and the new one is downloaded" 1 "$(downloads)"

# An ID that only ends in the same digits is another episode.
setup
add 5 "Farvel" 01
have 01 "Farvel" 101
run_drtv -d "$DRTV_LIB" "$season"
assert_eq "a partial ID is no match" "video 101" "$(video_of "01 - Farvel")"

# --- files that can't be told apart, or aren't drtv-dl's -----------------------------------
setup
add 5 "Farvel" 101
have 01 "Farvel" 101
cp "$d/Sange - S01E01 - Farvel.mp4" "$d/Sange - S01E01 - Farvel.avi"
run_drtv -d "$DRTV_LIB" "$season"
assert_eq "two videos under one name are left alone" "video 101" "$(video_of "01 - Farvel")"

setup
add 5 "Farvel" 101
have 01 "Farvel" 101
printf '<episodedetails><episode></episode>my own notes</episodedetails>\n' >"$d/Sange - S01E01 - Farvel.nfo"
run_drtv -d "$DRTV_LIB" "$season"
assert_contains "an NFO without a number is kept" "$(cat "$d/Sange - S01E01 - Farvel.nfo")" "my own notes"
assert_eq "with its video" "video 101" "$(video_of "01 - Farvel")"

# --- the NFO has to be there before the video, for Jellyfin -----------------------------------
setup
add 5 "Farvel" 101
have 01 "Farvel" 101
rm "$d/Sange - S01E01 - Farvel.nfo"
run_drtv -d "$DRTV_LIB" "$season"
assert_eq "without an NFO it is not renamed" "video 101" "$(video_of "01 - Farvel")"
assert_eq "but downloaded" 1 "$(downloads)"

setup
add 5 "Farvel" 101
have 01 "Farvel" 101
printf '<episodedetails>there first</episodedetails>\n' >"$d/Sange - S01E05 - Farvel.nfo"
run_drtv -d "$DRTV_LIB" -n "$season"
assert_not_contains "an NFO at the new name stops the rename" "$STDERR" "renumbered"
assert_contains "and is left as it is" "$(cat "$d/Sange - S01E05 - Farvel.nfo")" "there first"

# --- many of the same title: each video is probed once ------------------------------------------
setup
for n in 11 12 13 14; do add "$n" "Sange" "2$n"; done
for n in 01 02 03; do have "$n" "Sange" "1$n"; done
run_drtv -d "$DRTV_LIB" -n "$season"
assert_eq "three videos, three probes" 3 "$(grep -c format_tags "$STUBLOG/ffprobe.log" || true)"

# --- a rename that fails is undone, and not downloaded over --------------------------------------
setup
add 5 "Farvel" 101
have 01 "Farvel" 101
mkdir "$TMP/mvbin"
cat >"$TMP/mvbin/mv" <<EOF
#!/usr/bin/env bash
[[ "\${*: -1}" != *"S01E05 - Farvel.mp4" ]] || exit 1
exec "$(command -v mv)" "\$@"
EOF
chmod +x "$TMP/mvbin/mv"
real_path="$PATH"
PATH="$TMP/mvbin:$PATH"
run_drtv -d "$DRTV_LIB" "$season"
PATH="$real_path"
assert_contains "it is reported" "$STDERR" "warning: could not rename"
assert_exit "and the run fails" 1
assert_eq "the video is where it was" "video 101" "$(video_of "01 - Farvel")"
assert_file_exists "with its thumbnail" "$d/Sange - S01E01 - Farvel-thumb.jpg"
assert_file_exists "and its NFO" "$d/Sange - S01E01 - Farvel.nfo"
assert_eq "nothing has the new name" 0 "$(find "$d" -name '*S01E05*' | grep -c '' || true)"
assert_eq "nothing is downloaded" 0 "$(downloads)"
run_drtv -d "$DRTV_LIB" "$season"
assert_eq "the next run renames it" "video 101" "$(video_of "05 - Farvel")"
