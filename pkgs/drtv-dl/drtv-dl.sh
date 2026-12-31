usage() {
  # requested help goes to stdout; usage errors go to stderr
  [[ "${1:-0}" == 0 ]] || exec >&2
  cat <<'EOF'
Usage: drtv-dl [-d DIR] [-t DIR] [-l] [-n] [-r] [-c] [URL...] [extra yt-dlp options...]

Download one or more DRTV (dr.dk/drtv) series, seasons or films,
named so Jellyfin picks them up:

  Series Name/Season 10/Series Name - S10E05 - Episode Title.ext
  Film Name (1968)/Film Name (1968).ext

Episodes whose file already exists on disk are skipped up front via a cheap
playlist scan (one API request per season) instead of being re-extracted
one webpage at a time on every run. Films never appear in a playlist, so
they are probed with a metadata-only extraction instead; either way,
existing video files are never re-downloaded or rewritten. An empty file at
a video's name does not count as one: it is removed and the video fetched.
An episode DR has only given a new number is renamed, not downloaded again.

Jellyfin NFO files and artwork are generated alongside the downloads:
tvshow.nfo, poster and season posters per series, an .nfo and thumb image
per episode, and an .nfo plus poster per film. The NFOs carry
<lockdata>true</lockdata>, so Jellyfin keeps DR's metadata instead of
guessing (often wrongly) via TVDB/TMDB. Each video's NFO is written before
the video itself arrives, since Jellyfin reads it only when it first adds
the video. Only DR's own .info.json files are
turned into NFOs and removed; ones other tools left in the library are not
touched.

With no URLs, they are read from a drtv-series.txt in the library root
(see -d): one series or season URL per line; blank lines, #-comments and
anything after the URL are ignored, and so (with a warning) is a line that
is not a dr.dk URL - unlike the command line, the file passes no options. Keep one next to your series and
staying current is just:

  cd /mnt/series && drtv-dl -n    # list episodes you don't have yet
  cd /mnt/series && drtv-dl       # download them

A "# rating: VALUE" line in that file (e.g. "# rating: G") gives everything
the library holds that parental rating: it is written as <customrating> into
every tvshow.nfo, episode and film NFO generated from then on, URLs given on
the command line included, so a Jellyfin user with a rating limit and
"block unrated items" still sees DR's children's shows, which carry no
rating of their own. To older versions of drtv-dl the line is a comment. The
last such line wins. Jellyfin reads the NFO when it first adds an item, so
content already in a Jellyfin library has to be rated there once.

An episode whose video is on disk but whose .nfo is missing (an interrupted
run, or a library predating the sidecars) is re-extracted on its own with
--skip-download, so an ordinary run repairs the gap for the few episodes
that have one instead of needing -r over the whole library.

Progress is reported per finished file against the number the run set out to
fetch, with a rolling estimate of the time left:

  drtv-dl: [7/23] finished: Rolf Rotte/Season 10/... - 16 left, ~1h12m

Each downloaded video is checked before it counts: flushed to disk and read
back past the page cache, it must have both an audio and a video stream of
the same length, and decode without errors (about 30s for a half-hour
episode). One that fails is moved to .drtv-broken/ in the library root, which
Jellyfin is told to skip, and downloaded once more straight away, while DR
still offers it; if that copy fails too, it is named in the summary and the
next run tries again. The broken copy is deleted once a good one arrives. A fragment
yt-dlp cannot fetch fails that video instead of leaving a gap in it, and the
download holds a sleep inhibitor, so an idle suspend cannot cut it short
(closing a laptop's lid still suspends).

Options:
  -d DIR   root of your TV library (default: current directory)
  -t DIR   do yt-dlp's work (fragments, merging, embedding) on local disk
           under DIR and move only each finished video into the library:
           on a network share each of those steps otherwise rewrites the
           whole file over the network. Needs about three times the
           largest video free. A video whose move into the library was cut
           short is noticed and fetched again on the next run with -t.
           One run at a time per library and DIR.
  -l       don't download; print the episode links instead, one per line
           (e.g. drtv-dl -l URL > links.txt)
  -n       don't download; list videos that are not on disk yet, one per
           line, plus a count of those missing their NFO sidecar. Films are
           probed one request each; series/seasons cost one per season.
  -r       recheck every episode with a full extraction even if its file
           exists, regenerating NFOs and images along the way (use it when
           renames make the fast skip misjudge - routine sidecar gaps are
           repaired by an ordinary run); video files are left untouched
  -c       don't download; delete yt-dlp's leftover scratch files (.part,
           .part-FragN, .ytdl and per-format streams) from runs that were
           interrupted. Every run reports what it finds. Don't use it while
           another drtv-dl is downloading into the same library.
  -h       show this help

Several URLs can be given; anything that isn't a DRTV URL is passed
straight to yt-dlp. Options must come before the first URL: anything
after it is passed through, so a trailing -n reaches yt-dlp (where it
means --netrc) instead of enabling check mode.
EOF
  exit "${1:-0}"
}

dest="."
scratch=""
links_only=0
check_only=0
recheck=0
clean_only=0
while getopts ":d:t:clnrh" opt; do
  case "$opt" in
    d) dest="$OPTARG" ;;
    t) scratch="$OPTARG" ;;
    c) clean_only=1 ;;
    l) links_only=1 ;;
    n) check_only=1 ;;
    r) recheck=1 ;;
    h) usage ;;
    :)
      echo "drtv-dl: option -$OPTARG requires an argument" >&2
      usage 1
      ;;
    *)
      echo "drtv-dl: unknown option -$OPTARG" >&2
      usage 1
      ;;
  esac
done
shift $((OPTIND - 1))
if [[ $((links_only + check_only + recheck + clean_only)) -gt 1 ]]; then
  echo "drtv-dl: -l, -n, -r and -c cannot be combined" >&2
  exit 1
fi

# `-d lib/` has to behave exactly like `-d lib`. Two different spellings of the
# same file meet in this script - yt-dlp's -o template, which renders "lib//X",
# and find, which reports "lib/X" - and the scanned_bases lookup that stops an
# episode being counted twice compares one against the other. A trailing slash
# makes that comparison miss every time, so the "N of M already on disk"
# summary counts the sidecar repairs the playlist scan handed over a second
# time. "/" is the one path that is nothing but a slash and keeps it.
while [[ "$dest" == */ && "$dest" != / ]]; do dest="${dest%/}"; done

# An interrupted run leaves yt-dlp's scratch files behind: the per-format
# streams it had not merged yet, fragment parts, resume data. media_exists
# below ignores them (its single-token extension rule), so they never cause a
# wrong skip - but nothing removes them either, and a half-fetched video stream
# is not free. Only yt-dlp's own scratch names are matched: subtitle and image
# files are left alone, since those may well be the user's own.
#
# A per-format stream is named Ep.f137.mp4, which is also what a finished video
# looks like when its title happens to end in ".f" and digits ("Kamera.f1").
# The finished one has its NFO beside it under that same base; a stream never
# does (its episode's NFO is Ep.nfo), so that is what tells them apart.
#
# -H everywhere this script hands $dest to find: a library root given as a
# symlink is otherwise examined as the link itself and never descended into.
# find's list goes through a file, not a process substitution, so a part of the
# library it couldn't read fails the function (and -c with it).
find_leftovers() {
  local f found rc=0
  found="$(mktemp)"
  find -H "$dest" -regextype posix-extended -type f \
    \( -name '*.part' -o -name '*.part-Frag*' -o -name '*.ytdl' -o -name '*.temp' \
    -o -name '*.fvideo_*' -o -name '*.faudio_*' -o -regex '.*\.f[0-9]+\.[a-z0-9]+' \) \
    -print0 >"$found" || rc=1
  while IFS= read -r -d '' f; do
    if [[ "${f##*/}" =~ \.f[0-9]+\.[a-z0-9]+$ && -e "${f%.*}.nfo" ]]; then
      continue
    fi
    printf '%s\0' "$f"
  done <"$found"
  rm -f -- "$found"
  return "$rc"
}

fmt_size() {
  local b="$1"
  if [[ "$b" -ge 1073741824 ]]; then
    printf '%d.%d GB' $((b / 1073741824)) $((b % 1073741824 * 10 / 1073741824))
  elif [[ "$b" -ge 1048576 ]]; then
    printf '%d MB' $((b / 1048576))
  else
    printf '%d kB' $((b / 1024))
  fi
}

fmt_duration() {
  local s="$1"
  if [[ "$s" -ge 3600 ]]; then
    printf '%dh%02dm' $((s / 3600)) $((s % 3600 / 60))
  elif [[ "$s" -ge 60 ]]; then
    printf '%dm' $((s / 60))
  else
    printf '%ds' "$s"
  fi
}

# -c needs no URLs, so it runs before the subscription-file fallback below.
#
# "No leftover files" is a claim about the library, so it is only made after
# the library could actually be read: a mistyped -d used to print find's error
# and then that, and exit 0. The listing goes through a file rather than a
# process substitution, whose exit status is lost, and a file that would not go
# fails the run as well.
if [[ "$clean_only" == 1 ]]; then
  if [[ ! -d "$dest" ]]; then
    echo "drtv-dl: $dest is not a directory" >&2
    exit 1
  fi
  listing="$(mktemp)"
  trap 'rm -f "$listing"' EXIT
  clean_rc=0
  find_leftovers >"$listing" || clean_rc=1
  removed=0
  freed=0
  while IFS= read -r -d '' f; do
    size="$(stat -c %s "$f" 2>/dev/null || echo 0)"
    if rm -f -- "$f"; then
      removed=$((removed + 1))
      freed=$((freed + size))
      echo "drtv-dl: removed ${f#"$dest"/}"
    else
      clean_rc=1
    fi
  done <"$listing"
  if [[ "$clean_rc" != 0 ]]; then
    echo "drtv-dl: could not go through all of $dest - see the errors above" >&2
  elif [[ "$removed" -eq 0 ]]; then
    echo "drtv-dl: no leftover files in $dest" >&2
  fi
  if [[ "$removed" -gt 0 ]]; then
    echo "drtv-dl: removed $removed leftover file(s), freeing $(fmt_size "$freed")" >&2
  fi
  exit "$clean_rc"
fi

# With no URLs, fall back to the subscription file in the library root.
subs="$dest/drtv-series.txt"

# The library's parental rating, from a "# rating: VALUE" line in that same
# file. It is read whether or not URLs were given: the rating belongs to the
# library a video lands in, not to how it was asked for, and a one-off
# `drtv-dl -d lib URL` into a children's library must not leave behind the one
# unrated show that a "block unrated items" user cannot see. A comment is what
# keeps the line harmless to older versions, whose parser drops it. The regex
# lives in a variable because a quoted one is matched as a literal string; the
# value stops at whitespace, which also leaves a CRLF file's \r behind.
rating=""
rating_re='^[[:space:]]*#[[:space:]]*[Rr][Aa][Tt][Ii][Nn][Gg][[:space:]]*:[[:space:]]*([^[:space:]#]+)'
if [[ -f "$subs" ]]; then
  while IFS= read -r line || [[ -n "$line" ]]; do
    if [[ "$line" =~ $rating_re ]]; then
      rating="${BASH_REMATCH[1]}"
    fi
  done <"$subs"
fi

if [[ $# -eq 0 ]]; then
  if [[ ! -f "$subs" ]]; then
    echo "drtv-dl: no URLs given and no $subs to read them from" >&2
    usage 1
  fi
  # Only dr.dk URLs are taken from the file. On the command line, anything that
  # is not a URL passes through to yt-dlp as an option, and some of yt-dlp's
  # options run commands (--exec); the file sits on a share other machines can
  # write to, so a line there must never become one.
  sub_urls=()
  while read -r url _ || [[ -n "$url" ]]; do
    url="${url%$'\r'}"
    if [[ -z "$url" || "$url" == \#* ]]; then
      continue
    fi
    if [[ "$url" =~ ^https?://([a-z0-9-]+\.)*dr\.dk/ ]]; then
      sub_urls+=("$url")
    else
      echo "drtv-dl: warning: ignoring \"$url\" in $subs: not a dr.dk URL" >&2
    fi
  done <"$subs"
  if [[ ${#sub_urls[@]} -eq 0 ]]; then
    echo "drtv-dl: no URLs in $subs" >&2
    exit 1
  fi
  echo "drtv-dl: using ${#sub_urls[@]} URLs from $subs" >&2
  set -- "${sub_urls[@]}"
fi

# Warnings are printed as they happen, but an overnight run buries them in
# thousands of progress lines - collect them so the summary at the end can
# repeat them all in one place.
warnings=()
warn() {
  echo "drtv-dl: warning: $*" >&2
  warnings+=("$*")
}

# DRTV's site puts the *season* URL in the address bar while you browse a
# show, so it is easy to subscribe to one season thinking it is the whole
# series. Warn when a season URL names a show that has more seasons.
season_api='https://api.drtv-platform.dr.dk/api/page?device=web_browser&item_detail_expand=all&lang=da&max_list_prefetch=3&path='
check_single_season() {
  local url="$1" path msg
  path="${url#*://*/drtv}"
  msg="$(curl -fsSL -m 10 "$season_api${path%/}" 2>/dev/null | jq -r --arg url "$url" '
    .item as $item
    | ($item.show.seasons.items | length) as $n
    | if $n > 1 then
        "\($url) is only season \($item.seasonNumber) of \"\($item.show.title)\", which has \($n) seasons;"
        + " use https://www.dr.dk/drtv\($item.show.path) to get every season"
      else empty end' 2>/dev/null)" || return 0
  if [[ -n "$msg" ]]; then
    warn "$msg"
  fi
}

# yt-dlp's DRTV extractor only matches the canonical slug URLs
# (/drtv/serie/rolf-rotte_7190). Bare-ID URLs like /drtv/serie/7190
# redirect there in a browser, so resolve them the same way first.
args=()
playlist_urls=()
# Everything that can't be covered by the cheap playlist scan below (films,
# direct episode links, and - under -r - the playlists too) goes through a
# --skip-download probe instead; passthrough yt-dlp options tag along.
probe_args=()
probe_has_url=0
# how many of probe_args are URLs rather than passthrough yt-dlp options, so -n
# can tell when a probe came back with fewer answers than it asked questions
probe_url_count=0
for url in "$@"; do
  if [[ "$url" =~ ^https?://(www\.)?dr\.dk/drtv/(serie|saeson)/[0-9]+/?$ ]]; then
    # One GET serves both detection paths: -w appends the post-redirect URL
    # after the body, and the body is kept for the canonical-<link> fallback
    # used when the server answers 200 with the SPA page instead of redirecting.
    page="$(curl -fsSL -m 20 -w '\n%{url_effective}' "$url" 2>/dev/null)" || page=""
    resolved="${page##*$'\n'}"
    page="${page%$'\n'*}"
    if [[ ! "$resolved" =~ _[0-9]+/?$ ]]; then
      resolved="$(grep -oP '<link[^>]*rel="canonical"[^>]*href="\K[^"]+' <<<"$page" | head -n 1)" ||
        resolved="$(grep -oP '<link[^>]*href="\K[^"]+(?="[^>]*rel="canonical")' <<<"$page" | head -n 1)" ||
        resolved=""
    fi
    [[ "$resolved" == /* ]] && resolved="https://www.dr.dk$resolved"
    # What the page answered becomes an argument to yt-dlp, which takes
    # anything that is not a URL for an option; only a dr.dk URL is used.
    if [[ ! "$resolved" =~ ^https?://([a-z0-9-]+\.)*dr\.dk/ ]]; then
      resolved=""
    fi
    if [[ -n "$resolved" && "${resolved%/}" == "${url%/}" ]]; then
      : # newer shows and seasons have no slug: the page names this URL its own
    elif [[ -n "$resolved" ]]; then
      echo "drtv-dl: resolved $url -> $resolved" >&2
      url="$resolved"
    else
      warn "could not resolve $url to its canonical (slug) form;" \
        "yt-dlp may not recognise it - use the URL from your browser's address bar"
    fi
  fi
  if [[ "$url" =~ ^https?://(www\.)?dr\.dk/drtv/(serie|saeson)/[^/]+/?$ ]]; then
    playlist_urls+=("$url")
    if [[ "$recheck" == 1 ]]; then
      probe_args+=("$url")
      probe_has_url=1
    fi
    if [[ "$url" == */drtv/saeson/* ]]; then
      check_single_season "$url"
    fi
  else
    # films and direct episode links; under -n these are probed for their
    # filename only, which is one request each and no info.json
    probe_args+=("$url")
    if [[ "$url" == http* ]]; then
      probe_has_url=1
      probe_url_count=$((probe_url_count + 1))
    fi
  fi
  args+=("$url")
done

if [[ "$links_only" == 1 ]]; then
  # A flat pass over a series URL yields its season playlists, not episodes
  # (the same reason the skip scan below expands series first), so swap each
  # series for its seasons here. If the expansion comes back empty, keep the
  # original URL so yt-dlp still gets a chance to report what's wrong with it.
  links_args=()
  for url in "${args[@]}"; do
    if [[ "$url" =~ ^https?://(www\.)?dr\.dk/drtv/serie/[^/]+/?$ ]]; then
      expanded=()
      while IFS= read -r line; do
        [[ "$line" == http* ]] && expanded+=("$line")
      done < <(yt-dlp --ignore-errors --flat-playlist --print url "$url" 2>/dev/null || true)
      if [[ ${#expanded[@]} -gt 0 ]]; then
        links_args+=("${expanded[@]}")
      else
        links_args+=("$url")
      fi
    else
      links_args+=("$url")
    fi
  done
  exec yt-dlp --flat-playlist --print webpage_url "${links_args[@]}"
fi

# Scratch files for the rest of the run: the throwaway download archive fed
# to yt-dlp, the list of files this run actually downloaded (printed in the
# summary), the ones that arrived but failed the check in the announce hook
# below, and yt-dlp's captured stderr (its WARNING/ERROR lines are repeated in
# the summary, where they can't scroll out of sight).
tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT
archive="$tmpdir/archive"
manifest="$tmpdir/manifest"
broken="$tmpdir/broken"
errlog="$tmpdir/errlog"
: >"$archive"
: >"$manifest"
: >"$broken"
: >"$errlog"

# -t: yt-dlp downloads, merges and embeds in a work directory on local disk,
# then moves the finished video into the library. That move is a copy when the
# library is another filesystem, and not an atomic one: a run killed during it
# leaves a cut-short video at its final name, which every later run would take
# for downloaded. The source is deleted only after the copy, so a file still in
# the work directory whose library copy differs in size is exactly that case,
# and the library copy goes. Then the work directory is emptied: yt-dlp's
# leftovers there are not worth resuming. Each library gets its own work
# directory, so two of them can share one -t. Not under -n, which changes
# nothing. yt-dlp expands $VAR in --paths, so a "$" in either path is refused
# rather than send the files somewhere else.
work=""
if [[ -n "$scratch" ]]; then
  lib_abs="$(realpath -m -- "$dest")"
  work="$(realpath -m -- "$scratch")/drtv-dl-$(printf '%s' "$lib_abs" | sha1sum | cut -c1-12)"
  if [[ "$lib_abs$work" == *'$'* ]]; then
    echo "drtv-dl: -t cannot be used when the library or work path contains a \$" >&2
    exit 1
  fi
  if ! mkdir -p -- "$work"; then
    echo "drtv-dl: could not create the work directory $work" >&2
    exit 1
  fi
  # The name is predictable, and -t is often /tmp: whoever made it first owns
  # it. One that is a symlink or someone else's is refused rather than written
  # into (and emptied, below).
  if [[ -L "$work" || ! -d "$work" || ! -O "$work" ]] || ! chmod 700 -- "$work"; then
    echo "drtv-dl: $work is not a directory of your own; refusing to use it" >&2
    exit 1
  fi
  # The work directory is emptied only once every cut-short copy is gone: if
  # one could not be compared or removed (the share read-only, or gone for a
  # moment), its complete source here is the only good copy left, and the
  # truncated one in the library would pass for downloaded from then on. So
  # the run stops with both left as they are, and the next one tries again.
  #
  # Held for the whole run (fd 9 is inherited by yt-dlp, which is the part
  # doing the moving): a second run on the same library with the same -t
  # would otherwise empty this run's work directory under it, and could take
  # a video it is still copying into the library for one cut short and delete
  # it. Not under -n, which never touches the work directory.
  if [[ "$check_only" == 0 ]]; then
    exec 9<"$work"
    if ! flock -n 9; then
      echo "drtv-dl: another drtv-dl is downloading into this library with -t $scratch" >&2
      exit 1
    fi
    recovery_failed=0
    while IFS= read -r -d '' f; do
      rel="${f#"$work"/}"
      lib_copy="$lib_abs/$rel"
      [[ -f "$lib_copy" ]] || continue
      if ! src_size="$(stat -c %s -- "$f")" || ! lib_size="$(stat -c %s -- "$lib_copy")"; then
        recovery_failed=1
      elif [[ "$src_size" != "$lib_size" ]]; then
        if rm -f -- "$lib_copy" && [[ ! -e "$lib_copy" ]]; then
          echo "drtv-dl: removed $rel: its move into the library was cut short; downloading it again" >&2
        else
          echo "drtv-dl: could not remove $rel, whose move into the library was cut short" >&2
          recovery_failed=1
        fi
      fi
    done < <(find "$work" -type f -print0)
    if [[ "$recovery_failed" == 1 ]]; then
      echo "drtv-dl: left $work as it is, since it holds the only complete copy; fix the library and run again" >&2
      exit 1
    fi
    find "$work" -mindepth 1 -delete
  fi
fi

# One template serves both layouts. Films (/drtv/program/ URLs) carry no
# series/season/episode fields, so every %(field&...|)s piece conditioned on
# them renders empty and only the movie_name parts (synthesised below) remain:
#
#   episode:  Series/Season 01/Series - S01E05 - Episode.ext
#   film:     Film Name (1968)//Film Name (1968).ext
#
# The season directory must remain its own literal path segment (slashes
# inside %(...&...)s replacements are sanitised into "⧸"), so the film path
# keeps an empty component; "//" collapses and the file lands one level up.
# The episode thumb shares the same base so Jellyfin pairs them up.
#
# dest_tmpl is only for -o templates: yt-dlp expands %(...)s anywhere in the
# path, so a "%" in the library root itself must be doubled to stay literal.
dest_tmpl="${dest//\%/%%}"
outrel="%(series,movie_name)s/%(season_number&Season {:02d}|)s/%(series&{} - |)s%(season_number&S{:02d}|)s%(episode_number&E{:02d}|)s%(series& - |)s%(movie_name,episode,title)s"
outbase="$dest_tmpl/$outrel"
outtmpl="$outbase.%(ext)s"

# DRTV episode titles repeat the series name ("Rolf Rotte: Regnvejrsdagen");
# strip that prefix from episode/title, but only when it matches the series
# exactly (the backreference), so unrelated colons in titles are left alone.
# The last two rules build movie_name = "Title (Year)" for films, keyed on
# series being absent (it renders as the NA placeholder), with the year
# dropped when DR doesn't provide one. Every regex ends in an always-matching
# |.* branch: unmatched named groups are simply skipped, whereas a failed
# match would print a "Could not interpret" warning per rule and item.
meta_args=(
  --parse-metadata '%(series)s|%(episode)s:^(?:(?P<series>.+)\|(?P=series): (?P<episode>.+)|.*)$'
  --parse-metadata '%(series)s|%(title)s:^(?:(?P<series>.+)\|(?P=series): (?P<title>.+)|.*)$'
  --parse-metadata '%(series)s|%(title)s:^(?:NA\|(?P<movie_name>.+)|.*)$'
  --parse-metadata '%(series)s|%(title)s (%(release_year)s):^(?:NA\|(?P<movie_name>.+ \(\d{4}\))|.*)$'
)

# A video counts as "on disk" when a file with the expected base name and a
# single-token extension exists: yt-dlp names its leftovers after the final
# filename (Episode.mp4.part, Episode.mp4.ytdl, Episode.f137.mp4), so those all
# carry two tokens and the rule rules them out, and the NFO/image sidecars
# generated below are named explicitly. Subtitles and notes are named too: a
# library of Danish television is exactly where an external .srt turns up, and
# one sitting next to a video that is *not* there would otherwise mark the
# episode downloaded for good. So would an empty file, or a directory, at the
# video's name - neither of them is a video (drop_empty_media below deals with
# the empty file).
media_exists() {
  local f ext
  for f in "$1".*; do
    [[ -f "$f" && -s "$f" ]] || continue
    ext="${f#"$1".}"
    [[ "$ext" == *.* ]] && continue
    case "$ext" in
      nfo | jpg | jpeg | png | webp) continue ;;
      srt | vtt | ass | ssa | sub | txt) continue ;;
    esac
    return 0
  done
  return 1
}

# media_exists no longer counts an empty video, but yt-dlp still does: any file
# at the final name is "already downloaded" to it, so an empty one would be
# skipped by the download as well and stay empty for good. There is nothing in
# it to lose, so it goes, and the download fetches the episode again. Not under
# -n, which only reports it missing.
drop_empty_media() {
  local f ext
  for f in "$1".*; do
    [[ -f "$f" && ! -s "$f" ]] || continue
    ext="${f#"$1".}"
    [[ "$ext" == *.* ]] && continue
    case "$ext" in
      nfo | jpg | jpeg | png | webp) continue ;;
      srt | vtt | ass | ssa | sub | txt) continue ;;
    esac
    if rm -f -- "$f"; then
      echo "drtv-dl: removed empty ${f#"$dest"/}; downloading it again" >&2
    fi
  done
}

# DR renumbers episodes now and then, and the number is part of the file name, so a
# renumbered episode would be downloaded again beside its old copy. Its ID stays the
# same, though, and --embed-metadata puts the episode's URL, which ends in it, in the
# video's comment. (Title and length prove nothing: some shows give every episode the
# same ones.) Sets renumbered_old to the base name of the old copy: the same title
# under a number DR does not list it at, one video with that ID in it, and an NFO with
# a number in. Without that NFO, or with one at the new name already, it is left alone.
# Each video is asked for its URL once a run: they are on a network share.
renumbered_old=""
rename_failed=0
declare -A video_urls=()
renumbered_from() {
  local base="$1" id="$2" dir name head tail f g old mid videos ours
  renumbered_old=""
  [[ ! -e "$base.nfo" ]] || return 1
  id="${id%/}"
  id="${id##*/}"
  id="${id##*_}"
  dir="${base%/*}"
  name="${base##*/}"
  [[ -n "$id" && "$name" =~ ^(.*\ -\ S[0-9]+E)[0-9]+(\ -\ .+)$ ]] || return 1
  head="${BASH_REMATCH[1]}" tail="${BASH_REMATCH[2]}"
  ours="^https?://([a-z0-9-]+\.)*dr\.dk/drtv/[^[:space:]]*[/_]$id/?\$"
  [[ "$id" =~ ^[A-Za-z0-9-]+$ ]] || return 1
  for f in "$dir/$head"*"$tail".*; do
    old="${f%.*}"
    mid="${old#"$dir/$head"}"
    mid="${mid%"$tail"}"
    [[ "$mid" =~ ^[0-9]+$ && "$old" == "$dir/$head$mid$tail" ]] || continue
    [[ "${f##*.}" =~ ^(mp4|mkv|m4v|webm)$ && -s "$f" && -z "${listed_bases["$old"]:-}" ]] || continue
    [[ -z "${video_urls["$f"]+x}" || "${video_urls["$f"]}" =~ $ours ]] || continue
    videos=0
    for g in "$old".*; do
      case "${g#"$old".}" in
        *.* | nfo | jpg | jpeg | png | webp | srt | vtt | ass | ssa | sub | txt) ;;
        *) videos=$((videos + 1)) ;;
      esac
    done
    [[ "$videos" == 1 ]] || continue
    grep -qs '<episode>[0-9][0-9]*</episode>' "$old.nfo" || continue
    if [[ -z "${video_urls["$f"]+x}" ]]; then
      video_urls["$f"]="$(ffprobe -v error -show_entries format_tags=comment -of default=nw=1:nk=1 -i "$f" 2>/dev/null)" ||
        video_urls["$f"]=""
    fi
    [[ "${video_urls["$f"]}" =~ $ours ]] || continue
    renumbered_old="$old"
    return 0
  done
  return 1
}

# Gives the old copy its new number. The NFO goes first, with the new number and the
# library's rating in it, because Jellyfin reads it only when the video appears; the
# video goes last. If anything fails, what was moved is moved back.
renumber() {
  local old="$1" new="$2" f rest number video="" ok=0 lang tmp
  local -a moved=()
  number="${new##*/}"
  [[ "$number" =~ ^.*\ -\ S[0-9]+E([0-9]+)\ -\  ]] || return 1
  number="$((10#${BASH_REMATCH[1]}))"
  tmp="$(mktemp "${new%/*}/.renumber.XXXXXX" 2>/dev/null)" || return 1
  NUMBER="$number" RATING="$rating" jq -Rjs '
    def esc: gsub("&"; "&amp;") | gsub("<"; "&lt;") | gsub(">"; "&gt;");
    gsub("<episode>[0-9]+</episode>"; "<episode>\(env.NUMBER)</episode>")
    | gsub("[ \t]*<customrating>[^<]*</customrating>\n?"; "")
    | if env.RATING == "" then . else
        sub("(?<end></episodedetails>)"; "  <customrating>\(env.RATING | esc)</customrating>\n\(.end)")
      end' "$old.nfo" >"$tmp" 2>/dev/null &&
    [[ -s "$tmp" ]] && chmod 644 "$tmp" 2>/dev/null && mv -f -- "$tmp" "$new.nfo" && ok=1
  if [[ "$ok" == 0 ]]; then
    # an NFO at the new name now is another run's
    rm -f -- "$tmp" 2>/dev/null || true
    return 1
  fi
  # "X.da.srt" is this video's; "X.Live.srt" may be another's
  lang='^(\.[a-z]{2,3}([-_][A-Za-z]+)*)?\.(srt|vtt|ass|ssa|sub)$'
  for f in "$old".* "$old-thumb.jpg"; do
    [[ -f "$f" ]] || continue
    rest="${f#"$old"}"
    if [[ "$rest" =~ ^\.(mp4|mkv|m4v|webm)$ ]]; then
      video="$rest"
    elif [[ "$rest" == -thumb.jpg || "$rest" =~ $lang ]]; then
      # one already at the new name is newer: this one stays behind
      [[ ! -e "$new$rest" ]] || continue
      mv -- "$f" "$new$rest" 2>/dev/null || { ok=0; break; }
      moved+=("$rest")
    fi
  done
  if [[ "$ok" == 1 && -n "$video" && ! -e "$new$video" ]] && mv -- "$old$video" "$new$video" 2>/dev/null; then
    rm -f -- "$old.nfo" || true
    echo "drtv-dl: DR renumbered ${old#"$dest"/}; renamed it to ${new##*/}" >&2
    return 0
  fi
  for rest in ${moved[@]+"${moved[@]}"}; do
    mv -n -- "$new$rest" "$old$rest" 2>/dev/null || true
  done
  rm -f -- "$new.nfo" 2>/dev/null || true
  return 1
}

# Re-running on a series normally re-extracts every episode (webpage + stream
# data) just to learn its filename and say "has already been downloaded" - and
# then re-runs the Metadata postprocessor on the existing file. To skip all of
# that without keeping a persistent archive file, scan the season playlists
# flat (the season API response already carries series/season/episode fields,
# so --print filename yields the real output path with only the extension
# unknown), and feed the episodes whose file already exists to yt-dlp as a
# throwaway --download-archive: yt-dlp matches archive ids against the URL
# slug before extraction, so those episodes cost no requests at all. The
# archive is deleted afterwards - the files on disk stay the source of truth.
# -n reuses the same scan, but prints the episodes whose file is missing
# instead of downloading them.
#
# The scan also notices episodes whose video is on disk but whose .nfo is not
# (a run interrupted between the two, or a library older than the sidecars).
# Those are neither skipped nor downloaded: they join the --skip-download probe
# below, which regenerates the sidecars for one episode at the cost of one
# extraction. Before this, the only cure was -r over the whole library - a full
# extraction of every episode to repair a handful. The thumbnail is not part of
# the test: DR does not have one for every video, and an episode that will
# never have one would otherwise be re-probed on every single run.
skip_args=()
scanned=0
present=0
sidecar_urls=()
sidecar_missing=0
# bases the playlist scan has already accounted for, so the probe below doesn't
# count the sidecar repairs it hands over a second time
declare -A scanned_bases=()
if [[ "$check_only" == 1 && ${#playlist_urls[@]} -eq 0 && "$probe_has_url" == 0 ]]; then
  echo "drtv-dl: -n: no URLs to check" >&2
  exit 1
fi
if [[ "$recheck" == 0 && ${#playlist_urls[@]} -gt 0 ]]; then
  season_urls=()
  serie_urls=()
  for url in "${playlist_urls[@]}"; do
    if [[ "$url" == */drtv/serie/* ]]; then
      serie_urls+=("$url")
    else
      season_urls+=("$url")
    fi
  done
  # Both scans run through files rather than process substitutions so that
  # their exit status survives: with --ignore-errors yt-dlp carries on past a
  # playlist it cannot read and exits 1 at the end, and -n has to know - a list
  # of what is missing that silently left a season out reads as "you have it".
  # (An ordinary run does not need telling: the download pass tries the same
  # URLs and reports them itself.)
  scan_failed=0
  # A flat scan of a series stops at its seasons, so expand those first.
  if [[ ${#serie_urls[@]} -gt 0 ]]; then
    yt-dlp --ignore-errors --flat-playlist --print url "${serie_urls[@]}" \
      >"$tmpdir/seasons" 2>"$tmpdir/scan-errors" || scan_failed=1
    while IFS= read -r line; do
      [[ "$line" == http* ]] && season_urls+=("$line")
    done <"$tmpdir/seasons"
  fi

  if [[ ${#season_urls[@]} -gt 0 ]]; then
    yt-dlp --ignore-errors --flat-playlist "${meta_args[@]}" \
      --output "$outtmpl" --print id --print filename --print url "${season_urls[@]}" \
      >"$tmpdir/episodes" 2>>"$tmpdir/scan-errors" || scan_failed=1
    # The whole list first: a renumbered episode is known by what DR lists beside it.
    declare -A listed_bases=()
    while IFS= read -r id && IFS= read -r name && IFS= read -r url; do
      listed_bases["${name%.*}"]=1
    done <"$tmpdir/episodes"
    while IFS= read -r id && IFS= read -r name && IFS= read -r url; do
      scanned=$((scanned + 1))
      # flat-playlist entries have no known extension, so this is ".NA" - but
      # strip whatever is there, the same way the film probe below has to
      base="${name%.*}"
      scanned_bases["$base"]=1
      [[ "$check_only" == 1 ]] || drop_empty_media "$base"
      if [[ "$scan_failed" == 0 ]] && ! media_exists "$base" &&
        renumbered_from "$base" "$url"; then
        old="$renumbered_old"
        if [[ "$check_only" == 1 ]]; then
          echo "drtv-dl: DR renumbered ${old#"$dest"/}; an ordinary run renames it to ${base##*/}" >&2
          present=$((present + 1))
          continue
        fi
        if ! renumber "$old" "$base"; then
          # downloading it now would leave two copies for good; the next run tries again
          warn "could not rename ${old#"$dest"/} to ${base##*/}, DR's new number for it"
          rename_failed=1
          present=$((present + 1))
          printf 'drtv %s\n' "$id" >>"$archive"
          continue
        fi
      fi
      if media_exists "$base"; then
        present=$((present + 1))
        # -s: an NFO cut off by an interrupted write is empty, and is no sidecar
        if [[ -s "$base.nfo" ]]; then
          if [[ "$check_only" == 0 ]]; then
            printf 'drtv %s\n' "$id" >>"$archive"
          fi
        else
          sidecar_missing=$((sidecar_missing + 1))
          if [[ "$check_only" == 0 ]]; then
            sidecar_urls+=("$url")
          fi
        fi
      elif [[ "$check_only" == 1 ]]; then
        printf '%s\n' "${base#"$dest/"}"
      fi
    done <"$tmpdir/episodes"
    if [[ "$check_only" == 0 ]]; then
      if [[ "$scanned" -gt 0 ]]; then
        echo "drtv-dl: $present of $scanned episodes already on disk; skipping those" >&2
        skip_args=(--download-archive "$archive")
      else
        warn "playlist scan found no episodes; checking everything"
      fi
      if [[ ${#sidecar_urls[@]} -gt 0 ]]; then
        echo "drtv-dl: $sidecar_missing episode(s) on disk have no .nfo; re-extracting just those" >&2
        probe_args+=("${sidecar_urls[@]}")
        probe_has_url=1
      fi
    fi
  elif [[ "$check_only" == 1 && "$probe_has_url" == 0 ]]; then
    echo "drtv-dl: -n: could not expand the URLs into season playlists" >&2
    exit 1
  fi
  if [[ "$check_only" == 1 && "$scan_failed" == 1 ]]; then
    warn "some series or seasons could not be scanned, so this list is incomplete:"
    grep -E '^ERROR:' "$tmpdir/scan-errors" | sort -u | sed 's/^/drtv-dl:   /' >&2 || true
  fi
fi

# -n for everything a playlist can't cover: films and direct episode links.
# One --skip-download extraction each buys the output filename, which is all
# the on-disk test needs - and nothing is written, not even an info.json.
if [[ "$check_only" == 1 && "$probe_has_url" == 1 ]]; then
  probed=0
  while IFS= read -r name; do
    [[ -n "$name" ]] || continue
    probed=$((probed + 1))
    scanned=$((scanned + 1))
    # a full extraction knows the real extension, where the flat playlist scan
    # only ever gets NA - strip whichever it is, or media_exists would look for
    # "Film (1990).mp4.*" and pronounce a film it already has missing
    base="${name%.*}"
    if media_exists "$base"; then
      present=$((present + 1))
    else
      rel="${base#"$dest/"}"
      # films render as "Film (1990)//Film (1990)": the template keeps an empty
      # season component so the season stays its own path segment. The
      # filesystem collapses it; the listing shouldn't show it.
      printf '%s\n' "${rel//\/\//\/}"
    fi
  done < <(yt-dlp --ignore-errors --skip-download --no-write-info-json \
    "${meta_args[@]}" --output "$outtmpl" --print filename "${probe_args[@]}" 2>"$tmpdir/probe-errors" || true)
  # DR takes films down again; a URL that answers nothing would otherwise be
  # missing from the list without a word, which reads as "you have it already"
  if grep -q 'DR login required' "$tmpdir/probe-errors"; then
    warn "$(grep -om 1 'DR login required.*' "$tmpdir/probe-errors")"
    scan_failed=1 # the films are not in the list
  elif [[ "$probed" -lt "$probe_url_count" ]]; then
    warn "$((probe_url_count - probed)) of $probe_url_count film/episode URLs could not be checked" \
      "- gone from DR, or a URL that no longer resolves"
    grep -E '^ERROR:' "$tmpdir/probe-errors" | sort -u | sed 's/^/drtv-dl:   /' >&2 || true
  fi
fi

if [[ "$check_only" == 1 ]]; then
  if [[ "$scanned" -eq 0 ]]; then
    echo "drtv-dl: warning: nothing could be scanned" >&2
    exit 1
  fi
  echo "drtv-dl: $((scanned - present)) of $scanned videos not on disk yet" >&2
  if [[ "$sidecar_missing" -gt 0 ]]; then
    echo "drtv-dl: $sidecar_missing more are on disk without an .nfo - an ordinary run repairs those" >&2
  fi
  [[ "${scan_failed:-0}" == 0 ]] || exit 1
  exit 0
fi

# Both info.json sweeps below go over the whole library, which is what lets
# them pick up an interrupted run's jsons on the next one. But the library may
# well hold other tools' downloads too - yt-dlp writes info.jsons for every
# site - and those are neither this script's to turn into NFOs nor its to
# delete. Every json DR's extractors write says so in extractor_key (DRTV,
# DRTVSeason, DRTVSeries). One that does not parse belongs to no one this can
# tell, and is left alone too.
is_dr_json() {
  jq -e '(.extractor_key // "") | startswith("DRTV")' "$1" >/dev/null 2>&1
}

# yt-dlp re-runs its metadata/subtitle embedding on any file that already
# exists, rewriting the whole video in place just to change nothing - on a
# NAS that takes minutes per file, silently. The playlist scan above spares
# episodes, but films never appear in a playlist, and -r bypasses the scan
# on purpose. Probe those URLs with --skip-download first: the extraction
# refreshes each video's info.json and thumbnail (the NFO pass below turns
# them into fresh sidecars), and every video whose file is already on disk
# goes into the download archive, so the download run only touches what is
# actually missing.
if [[ "$probe_has_url" == 1 ]]; then
  {
    yt-dlp --ignore-errors --skip-download \
      --write-info-json \
      --write-thumbnail --convert-thumbnails jpg \
      "${meta_args[@]}" \
      --output "$outtmpl" \
      --output "thumbnail:$outbase-thumb.%(ext)s" \
      --output "pl_thumbnail:$dest_tmpl/%(series)s/%(season_number&season{:02d}-poster|poster)s.%(ext)s" \
      --output "pl_infojson:$dest_tmpl/%(series)s/%(season_number&season{:02d}|tvshow)s" \
      "${probe_args[@]}" 2>&1 1>&3 | tee -a "$errlog" >&2
  } 3>&1 || true
  probe_scanned=0
  probe_present=0
  while IFS= read -r -d '' f; do
    base="${f%.info.json}"
    case "${base##*/}" in tvshow | season[0-9]*) continue ;; esac
    is_dr_json "$f" || continue
    drop_empty_media "$base"
    # an episode handed over by the playlist scan for sidecar repair is already
    # in its tallies; counting it again here would inflate both halves of the
    # "N of M already on disk" summary
    if [[ -z "${scanned_bases[$base]:-}" ]]; then
      probe_scanned=$((probe_scanned + 1))
      if media_exists "$base"; then
        probe_present=$((probe_present + 1))
      fi
    fi
    if media_exists "$base"; then
      # Two archive lines per video. The final id is what films and direct
      # URLs are checked against (after their unavoidable re-extraction);
      # season-playlist entries are checked against the URL slug *before*
      # extraction, so the slug line spares every already-present episode a
      # second full extraction when -r descends the playlists again.
      jq -r '"\(.extractor_key | ascii_downcase) \(.id)",
        "\(.extractor_key | ascii_downcase) \(.webpage_url // "" | rtrimstr("/") | split("/") | (last // "") | select(. != ""))"' \
        "$f" >>"$archive" || true
    fi
  done < <(find -H "$dest" -name '*.info.json' -type f -print0)
  scanned=$((scanned + probe_scanned))
  present=$((present + probe_present))
  if [[ "$probe_present" -gt 0 ]]; then
    echo "drtv-dl: $probe_present of $probe_scanned rechecked videos already on disk; leaving their files untouched" >&2
    skip_args=(--download-archive "$archive")
  fi
fi

# The NFO templates. They are defined ahead of the download because the
# before_dl hook below writes each video's NFO from them before the video
# itself arrives; the NFO pass after the download uses them again.
# DR ends nearly every description with when the video leaves DRTV
# ("... Udløber: 31. mar 2028", cut short as "Udløber: 3. jan 20" or just
# "Udløber" when DR truncates the text), and for many it is the whole description. In a
# library that keeps the video for good it is noise, so the plot drops it, and
# a description that was nothing else becomes no <plot> at all.
#
# For many series DR gives every episode the same text instead of a description
# of its own: the series description (sometimes behind the episode's title, or
# after a stock phrase), a stock phrase alone ("Tegnefilm med dansk tale"), or
# one blurb repeated through the series. On an episode that says nothing the
# series page does not, so episode_plot drops the stock phrase, cuts out the
# series description ($series_plot, read from tvshow.nfo - long enough to be
# a blurb, not a word that could sit inside a real description), and gives
# no plot at all for what is left if another episode of the series already
# carries that exact text ($siblings, read from their NFOs). The texts are
# compared escaped, the form they have in the NFOs.
# shellcheck disable=SC2016 # $series_plot and $siblings are jq variables
xml_esc='def esc: tostring | gsub("&"; "&amp;") | gsub("<"; "&lt;") | gsub(">"; "&gt;");
  def plot: (.description // "") | sub("\\s*Udløber(:[ 0-9.[:alpha:]]*)?$"; "")
    | sub("^\\s*Tegnefilm(serie)? med dansk tale\\.?\\s*"; "");
  def trim: sub("^\\s+"; "") | sub("\\s+$"; "");
  def episode_plot: plot | esc
    | (if ($series_plot | length) >= 30 then split($series_plot) | join("") else . end)
    | trim | . as $e
    | if $e != "" and (any($siblings[]; . == $e) | not) then $e else "" end;'
xml_decl='"<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>",'

# The library's rating (see the subscription file) goes in as <customrating>,
# not <mpaa>: it is the field Jellyfin's parental controls compare first, and
# it claims nothing about an official certificate DR never gave. Every NFO
# carries it, episodes included, rather than leaving episodes to inherit it
# from tvshow.nfo: Jellyfin stores an episode's effective rating when it saves
# the episode, so one scanned before its series had a rating stays unrated.
# shellcheck disable=SC2016 # $rating is a jq variable, not a shell one
tvshow_nfo="$xml_esc $xml_decl"'
  "<tvshow>",
  "  <title>\(.series // .title | esc)</title>",
  (plot as $p | if $p != "" then "  <plot>\($p | esc)</plot>" else empty end),
  (if $rating != "" then "  <customrating>\($rating | esc)</customrating>" else empty end),
  "  <lockdata>true</lockdata>",
  "</tvshow>"'

# shellcheck disable=SC2016 # $root is a jq variable, not a shell one
media_nfo="$xml_esc"'
  (if .series then "episodedetails" else "movie" end) as $root | '"$xml_decl"'
  "<\($root)>",
  "  <title>\((if .series then .episode else null end) // .title | esc)</title>",
  (if .series == null and .release_year then "  <year>\(.release_year)</year>" else empty end),
  (if .season_number != null then "  <season>\(.season_number)</season>" else empty end),
  (if .episode_number != null then "  <episode>\(.episode_number)</episode>" else empty end),
  (episode_plot as $p | if $p != "" then "  <plot>\($p)</plot>" else empty end),
  (if .release_timestamp then "  <\(if .series then "aired" else "premiered" end)>\((.release_timestamp | todate)[:10])</\(if .series then "aired" else "premiered" end)>" else empty end),
  (if .duration then "  <runtime>\(.duration / 60 | floor)</runtime>" else empty end),
  (if $rating != "" then "  <customrating>\($rating | esc)</customrating>" else empty end),
  "  <lockdata>true</lockdata>",
  "</\($root)>"'

# Besides the media file, have yt-dlp write the raw material for Jellyfin
# sidecars: an info.json per video (turned into an .nfo below and deleted),
# a landscape thumb next to each episode/film, and - via the playlist
# metafiles written for every series/season playlist it descends into -
# a tvshow info.json plus portrait poster/season posters in the series
# directory. Playlist metafiles are refreshed on every run, even when all
# episodes are skipped through the download archive.
#
# The download progress bar goes quiet during the slow tail of each episode
# (fragment merge, metadata/subtitle embedding, the move onto a NAS), which
# looks like a stall overnight. Announce every file the moment it is fully
# written, and record it for the summary (the wc runs when the hook fires,
# so the count grows as the run progresses). The logic lives in a scratch
# script because yt-dlp echoes the entire --exec command line before running
# it - this keeps that echo down to the script path plus the file name.
#
# Both scans above have run by now, so the number of videos this run set out to
# fetch is known: everything they looked at, minus what was already on disk.
# That turns the announcement into a position rather than a running total, with
# a projection from the average so far. It stays honest when the denominator
# can't be trusted (nothing scannable, or more files arriving than predicted -
# a season gaining episodes mid-run): past the total, it falls back to the
# plain count rather than printing a negative or a nonsense estimate.
remaining=0
if [[ "$scanned" -gt "$present" ]]; then
  remaining=$((scanned - present))
fi
started=$(date +%s)
# yt-dlp reports an absolute filepath; the library root is the same for every
# line of a run, so the announcements and the summary listing drop it
dest_abs="$(realpath -m -- "$dest")"

# Nothing about the run is baked into the script text. The library path is
# whatever the user passed to -d, and a single apostrophe in it - "Emil's
# videos" - used to close the quoting around it and leave a script that does
# not parse, so every announcement of an overnight run died with a syntax error
# and the summary reported nothing downloaded. The values travel through the
# environment instead, which yt-dlp hands on to --exec, and the heredoc is
# quoted so the script below is literal.
export DRTV_DEST="$dest_abs" DRTV_MANIFEST="$manifest" DRTV_BROKEN="$broken"
export DRTV_TOTAL="$remaining" DRTV_STARTED="$started"

# The hook is also where each video is checked, since it fires once the file
# is in its final place - after the merge, the embedding and the move onto a
# NAS, any of which can be the step that broke it. None of the failures this
# looks for make yt-dlp complain: a video whose fragments ran out early (the
# picture stops while the sound plays on), one saved without its audio, and
# one with holes of zero bytes where a suspend lost the share's writes. A video
# that fails goes to .drtv-broken/ under the library root rather than being
# deleted: the next run sees it missing and downloads it again, but if DR has
# taken the episode down by then, a copy with a broken stretch still beats
# none. A copy that passes deletes the broken one it replaces.
announce="$tmpdir/announce"
cat >"$announce" <<'EOF'
#!/bin/sh
f="$1"
url="${2:-}"
rel="$f"
case "$rel" in
  "$DRTV_DEST"/*) rel="${rel#"$DRTV_DEST"/}" ;;
esac
quarantine="$DRTV_DEST/.drtv-broken"

# Prints what is wrong with the video, or nothing.
check() {
  # Write the file out and drop it from the page cache before reading it back:
  # otherwise a write the share lost is served intact from local memory, and
  # the check passes the very file it exists to catch.
  if ! dd of="$1" oflag=nocache conv=notrunc,fdatasync count=0 status=none 2>/dev/null; then
    echo "it could not be written out to disk"
    return
  fi
  problem="$(ffprobe -v error -show_entries stream=codec_type,duration -of csv=p=0 -i "$1" 2>/dev/null |
    awk -F, '
      $1 == "video" && v == "" { v = $2 }
      $1 == "audio" && a == "" { a = $2 }
      END {
        if (v == "") print "it has no video stream"
        else if (a == "") print "it has no audio stream"
        else if (v + 0 > 0 && a + 0 > 0 && (v - a > 2 || a - v > 2))
          printf "its video lasts %ds but its audio %ds\n", v, a
      }')"
  if [ -n "$problem" ]; then
    echo "$problem"
    return
  fi
  # ffmpeg exits 0 after decoding garbage, so its error output is the verdict;
  # the first line says enough, and stopping there spares the rest of a decode
  # whose answer is already known.
  err="$(ffmpeg -nostdin -hide_banner -v error -i "$1" -map 0:v:0 -map 0:a:0 -f null - 2>&1 | head -n 1)"
  if [ -n "$err" ]; then
    echo "it does not decode cleanly ($err)"
  fi
}

reason="$(check "$f")"
if [ -n "$reason" ]; then
  q="$quarantine/$rel"
  if mkdir -p "$(dirname -- "$q")" && : >"$quarantine/.ignore" && mv -f -- "$f" "$q"; then
    where="moved to .drtv-broken/"
  else
    where="could not be moved aside"
  fi
  printf '%s\t%s\t%s\t%s\n' "$rel" "$reason" "$where" "$url" >>"$DRTV_BROKEN"
  label="BROKEN"
  detail="$rel - $reason; $where"
else
  if [ -e "$quarantine/$rel" ]; then
    rm -f -- "$quarantine/$rel"
    rmdir -p --ignore-fail-on-non-empty -- "$(dirname -- "$quarantine/$rel")" 2>/dev/null || true
  fi
  printf '%s\n' "$rel" >>"$DRTV_MANIFEST"
  label="finished"
  detail="$rel"
fi

# a broken video still took its turn, so it counts towards the position
n=$(cat -- "$DRTV_MANIFEST" "$DRTV_BROKEN" | wc -l)
left=$((DRTV_TOTAL - n))
if [ "$DRTV_TOTAL" -gt 0 ] && [ "$left" -ge 0 ]; then
  if [ "$left" -gt 0 ]; then
    eta=$((($(date +%s) - DRTV_STARTED) * left / n))
    if [ "$eta" -ge 3600 ]; then
      human="$((eta / 3600))h$(printf '%02d' $((eta % 3600 / 60)))m"
    elif [ "$eta" -ge 60 ]; then
      human="$((eta / 60))m"
    else
      human="${eta}s"
    fi
    printf 'drtv-dl: [%s/%s] %s: %s - %s left, ~%s\n' "$n" "$DRTV_TOTAL" "$label" "$detail" "$left" "$human"
  else
    printf 'drtv-dl: [%s/%s] %s: %s\n' "$n" "$DRTV_TOTAL" "$label" "$detail"
  fi
else
  printf 'drtv-dl: %s (%s this run): %s\n' "$label" "$n" "$detail"
fi
EOF
chmod +x "$announce"

# Jellyfin adds a video as soon as its file appears and reads the NFO beside
# it only then: an NFO that turns up later, from the pass after the download,
# is never read, so the episode keeps its file name for a title and has no
# description - for good, since <lockdata> then stops any refresh. So the NFO
# is written before the download starts, from the info.json yt-dlp has just
# written (before_dl runs after it), and the video lands next to it. The pass
# after the download still rewrites it, and removes it again for a video that
# never arrived. Only DR's own jsons are converted, as in that pass; the hook
# always exits 0, because a failing --exec fails the video it belongs to.
media_filter="$tmpdir/media-nfo.jq"
printf '%s\n' "$media_nfo" >"$media_filter"
series_filter="$tmpdir/series-plot.jq"
printf '%s\n' "$xml_esc plot | esc" >"$series_filter"
# Prints the plot of each NFO it is given, as it stands in the file (escaped),
# each followed by a NUL - except the one named by skip, the NFO being written.
plot_awk="$tmpdir/plot.awk"
cat >"$plot_awk" <<'EOF'
function emit(   i, s, j) {
  if (name != "" && name != skip) {
    i = index(buf, "<plot>")
    if (i) {
      s = substr(buf, i + 6)
      j = index(s, "</plot>")
      if (j) printf "%s%c", substr(s, 1, j - 1), 0
    }
  }
  buf = ""
}
FNR == 1 { emit(); name = FILENAME }
{ buf = buf $0 "\n" }
END { emit() }
EOF
export DRTV_RATING="$rating" DRTV_MEDIA_FILTER="$media_filter"
export DRTV_SERIES_FILTER="$series_filter" DRTV_PLOT_AWK="$plot_awk"

# Writes a video's NFO from its info.json, next to TARGET and renamed into place;
# exits 1 when it could not. Shared by the before_dl hook and the pass after the
# download, so both judge a plot against the same series description and the
# same sibling episodes. An episode's series directory is the parent of its
# "Season NN" directory; its description comes from tvshow.nfo, or - for a
# series new in this run, whose tvshow.nfo the pass after the download has not
# written yet - from the playlist metafile yt-dlp writes before the episodes.
nfo_writer="$tmpdir/write-nfo"
cat >"$nfo_writer" <<'EOF'
#!/bin/sh
json="$1"
target="$2"
dir="${target%/*}"
sdir=""
case "${dir##*/}" in "Season "[0-9]*) sdir="${dir%/*}" ;; esac
series_plot=""
siblings="[]"
if [ -n "$sdir" ] && jq -e '.series' "$json" >/dev/null 2>&1; then
  if [ -s "$sdir/tvshow.nfo" ]; then
    series_plot="$(awk -v skip= -f "$DRTV_PLOT_AWK" "$sdir/tvshow.nfo" | tr -d '\000')"
  else
    for m in "$sdir/tvshow.info.json" "$sdir"/season[0-9]*.info.json; do
      [ -s "$m" ] || continue
      series_plot="$(jq -r --arg series_plot "" --argjson siblings '[]' -f "$DRTV_SERIES_FILTER" "$m" 2>/dev/null)" || series_plot=""
      [ -n "$series_plot" ] && break
    done
  fi
  siblings="$(find "$sdir" -mindepth 2 -maxdepth 2 -name '*.nfo' -exec awk -v skip="$target" -f "$DRTV_PLOT_AWK" {} + |
    jq -Rs 'split("\u0000") | map(select(. != ""))')" || siblings="[]"
fi
if jq -r --arg rating "$DRTV_RATING" --arg series_plot "$series_plot" --argjson siblings "$siblings" \
  -f "$DRTV_MEDIA_FILTER" "$json" >"$target.tmp" 2>/dev/null && [ -s "$target.tmp" ]; then
  mv -f -- "$target.tmp" "$target"
else
  rm -f -- "$target.tmp"
  exit 1
fi
EOF
chmod +x "$nfo_writer"

early_nfo="$tmpdir/early-nfo"
cat >"$early_nfo" <<'EOF'
#!/bin/sh
json="$1"
case "$json" in *.info.json) ;; *) exit 0 ;; esac
[ -s "$json" ] || exit 0
jq -e '(.extractor_key // "") | startswith("DRTV")' "$json" >/dev/null 2>&1 || exit 0
"$DRTV_NFO_WRITER" "$json" "${json%.info.json}.nfo" || true
exit 0
EOF
chmod +x "$early_nfo"
export DRTV_NFO_WRITER="$nfo_writer"

# A machine that suspends mid-download can lose what it had not yet written
# out: on a network share the client gives up on the stalled writes, and the
# file is left with holes of zero bytes (the check above catches those after
# the fact). Hold a sleep inhibitor for the download - logind's and KDE's idle
# suspend honour it, closing a laptop's lid does not. Taking one needs logind
# and a polkit grant, which an SSH session may not get, and systemd-inhibit
# runs nothing at all when refused, so try it once and download unprotected,
# with a warning, rather than not at all.
inhibit=()
if command -v systemd-inhibit >/dev/null 2>&1; then
  if systemd-inhibit --what=sleep --who=drtv-dl --why="Downloading from DRTV" true 2>/dev/null; then
    inhibit=(systemd-inhibit --what=sleep --who=drtv-dl --why="Downloading from DRTV")
  else
    warn "could not block suspend (systemd-inhibit was refused);" \
      "a suspend mid-download can leave a broken file"
  fi
fi

# no exec (the shell kind): the trap above must clean up the scratch dir, and
# the NFO pass below must still run (yt-dlp's exit status is re-raised at the
# end). stderr is teed through the pipeline - shown live and kept for the
# summary; the pipeline keeps stdout (fd 3) untouched so the progress bar
# still renders on the terminal.
#
# yt-dlp skips a fragment that still fails after its retries and saves the
# video anyway - one whose picture stops early, or that jumps. Aborting that
# video instead leaves the episode missing, so the next run fetches it again.
#
# With -t the templates are relative to --paths home, the library, so yt-dlp
# works under temp and moves the finished files over; an absolute template
# would make it ignore --paths. The info.json and the thumbnail are written
# straight to the library either way, so the early NFO still lands first.
dl_root="$dest_tmpl/"
paths_args=()
if [[ -n "$work" ]]; then
  dl_root=""
  paths_args=(--paths "home:$lib_abs" --paths "temp:$work")
fi
dl_opts=(
  --abort-on-unavailable-fragments
  --embed-metadata
  --sub-langs all --embed-subs
  --concurrent-fragments 6
  --write-info-json
  --write-thumbnail --convert-thumbnails jpg
  "${meta_args[@]}"
  ${paths_args[@]+"${paths_args[@]}"}
  --output "$dl_root$outrel.%(ext)s"
  --output "thumbnail:$dl_root$outrel-thumb.%(ext)s"
  --output "pl_thumbnail:$dl_root%(series)s/%(season_number&season{:02d}-poster|poster)s.%(ext)s"
  --output "pl_infojson:$dl_root%(series)s/%(season_number&season{:02d}|tvshow)s"
  --exec "before_dl:$early_nfo %(__infojson_filename)q"
  --exec "after_move:$announce %(filepath)q %(webpage_url)q"
)
download() {
  local rc=0
  {
    "${inhibit[@]}" yt-dlp "${dl_opts[@]}" "$@" 2>&1 1>&3 | tee -a "$errlog" >&2
  } 3>&1 || rc=$?
  return "$rc"
}
status=0
download "${skip_args[@]}" "${args[@]}" || status=$?

# A video that failed its check is downloaded once more, straight away, rather
# than left for the next run. Waiting is what lost an episode for good: DR
# offers some only for a few days (a series that rotates a handful of episodes
# through at a time), and the usual cause of a broken file - a suspend that cost
# the share its pending writes - says nothing about the next copy. One retry,
# not a loop, so a video DR itself serves broken costs one extra download per
# run rather than an endless one. Only videos that were moved aside qualify:
# one left in place would read as "already downloaded" to yt-dlp. The
# passthrough options come along; the URLs among them do not, except where a
# URL is an option's value (--proxy http://...).
retry_urls=()
while IFS=$'\t' read -r rel reason where url; do
  if [[ "$where" == moved* && -n "$url" ]]; then
    retry_urls+=("$url")
  fi
done <"$broken"
if [[ ${#retry_urls[@]} -gt 0 ]]; then
  passthrough=()
  prev=""
  for a in "${args[@]}"; do
    if [[ "$a" != http://* && "$a" != https://* ]] || [[ "$prev" == -* ]]; then
      passthrough+=("$a")
    fi
    prev="$a"
  done
  echo "drtv-dl: ${#retry_urls[@]} video(s) failed their check; downloading them once more" >&2
  DRTV_TOTAL=$((remaining + ${#retry_urls[@]}))
  export DRTV_TOTAL
  rc=0
  download ${passthrough[@]+"${passthrough[@]}"} "${retry_urls[@]}" || rc=$?
  if [[ "$status" -eq 0 ]]; then
    status="$rc"
  fi
fi

# The videos the announce hook rejected count as failed downloads: each one is
# repeated in the summary, and the run exits non-zero even when yt-dlp didn't.
# One whose retry passed is in the manifest by now and no longer counts.
broken_n=0
declare -A counted_broken=()
while IFS=$'\t' read -r rel reason where url; do
  if grep -qFx -- "$rel" "$manifest" 2>/dev/null; then
    echo "drtv-dl: $rel failed its check ($reason); the second download is fine" >&2
    continue
  fi
  # a video that failed twice is listed twice; say it once
  if [[ -n "${counted_broken[$rel]-}" ]]; then
    continue
  fi
  counted_broken[$rel]=1
  broken_n=$((broken_n + 1))
  if [[ "$where" == moved* ]]; then
    warn "$rel failed its check: $reason; moved to ${dest}/.drtv-broken - the next run downloads it again"
  else
    warn "$rel failed its check: $reason; it could not be moved aside, so the next run" \
      "will take it for downloaded - delete it to have it fetched again"
  fi
done <"$broken"

# Turn every info.json from this run into a Jellyfin NFO
# (https://jellyfin.org/docs/general/server/metadata/nfo/) and delete it -
# the jsons never outlive a run, so any file found here is fresh.
# <lockdata>true</lockdata> stops Jellyfin's online scrapers from
# overwriting DR's metadata; the mismatched TVDB/TMDB guesses are exactly
# what these files exist to prevent.
# Writes an NFO beside its final name and renames it into place. A redirect
# straight onto the NFO truncates it before jq has produced a byte, so a run
# cut off in between, or a jq that fails, left an empty NFO - which then passed
# for a sidecar and was never repaired - or emptied a good one.
write_nfo() {
  local filter="$1" json="$2" target="$3"
  if jq -r --arg rating "$rating" --arg series_plot "" --argjson siblings '[]' \
    "$filter" "$json" >"$target.tmp" && [[ -s "$target.tmp" ]] &&
    mv -- "$target.tmp" "$target"; then
    echo "drtv-dl: wrote $target"
    return 0
  fi
  rm -f -- "$target.tmp"
  warn "could not turn ${json#"$dest"/} into ${target##*/}; left as it was"
  return 1
}

# When only a season playlist was processed (season URL subscriptions, or a
# series whose own artwork is missing), promote a season poster to the
# series poster Jellyfin looks for.
ensure_poster() {
  # plain glob loops, not compgen: the bash behind writeShellApplication is
  # built --disable-progcomp, so the compgen builtin does not exist there
  local p
  for p in "$1"/poster.*; do
    [[ -e "$p" ]] && return 0
  done
  for p in "$1"/season[0-9]*-poster.*; do
    [[ -e "$p" ]] || continue
    cp -- "$p" "$1/poster.${p##*.}"
    break
  done
}

# DR fills the poster slot with a generic play-button placeholder (a fixed
# ImageId) for every show without portrait artwork - most of the children's
# series - and the playlist thumbnail download above then writes that
# placeholder over poster.jpg on every run. The real artwork for those shows
# lives in the square/tile/wallpaper slots, so when the metadata shows the
# poster is the placeholder, overwrite the downloaded file with the best of
# those instead.
placeholder_image="ImageId='16099618'"

# Every image URL comes out of an info.json, which sits in the library on a
# share and is read back from there, so it is not taken on trust: anything but
# https is refused, and so is a redirect to anything else. A file:// URL would
# otherwise have curl copy a local file - the age key, say - into poster.jpg on
# the share, and a URL starting with a dash would be read as an option.
fetch_image() {
  local url="$1" out="$2"
  if [[ "$url" != https://* ]]; then
    warn "ignored an image URL that is not https: ${url:0:80}"
    return 1
  fi
  curl -fsSL -m 30 --proto =https --proto-redir =https -o "$out" "$url"
}

fix_placeholder_poster() {
  local json="$1" target="$2" url
  jq -e --arg ph "$placeholder_image" \
    '[.thumbnails[]? | select(.id == "poster") | .url // ""] | first // "" | contains($ph)' \
    "$json" >/dev/null || return 0
  url="$(jq -r --arg ph "$placeholder_image" '
    [.thumbnails[]? | select((.url // "") | contains($ph) | not)] as $t
    | [$t[] | select(.id == "square")] + [$t[] | select(.id == "tile")]
      + [$t[] | select(.id == "wallpaper")]
    | (first | .url) // empty' "$json")"
  [[ -n "$url" ]] || return 0
  # the alternatives are often PNGs; DR's resize service transcodes on
  # request, so ask for jpg to match the .jpg name the file keeps. The pattern
  # has to be quoted as a whole: bash removes quotes from the pattern half of
  # ${var//pat/rep} before matching, so a bare Format='png' looks for
  # Format=png without the apostrophes and never matches DR's URLs at all -
  # which left every replaced poster a PNG under a .jpg name.
  url="${url//"Format='png'"/"Format='jpg'"}"
  if fetch_image "$url" "$target.tmp"; then
    mv -- "$target.tmp" "$target"
    echo "drtv-dl: replaced placeholder poster: $target"
  else
    rm -f -- "$target.tmp"
    warn "could not replace placeholder poster $target"
  fi
}

while IFS= read -r -d '' f; do
  dir="${f%/*}"
  base="${f%.info.json}"
  if ! is_dr_json "$f"; then
    # a json that parses but is some other extractor's is simply not ours; one
    # that does not parse may be a DR one cut off, so it is worth a word
    jq -e . "$f" >/dev/null 2>&1 ||
      warn "${f#"$dest"/} does not parse; left in place"
    continue
  fi
  case "${base##*/}" in
    tvshow)
      write_nfo "$tvshow_nfo" "$f" "$dir/tvshow.nfo" || continue
      fix_placeholder_poster "$f" "$dir/poster.jpg"
      ensure_poster "$dir"
      ;;
    season[0-9]*)
      # a season playlist only stands in for the series when nothing has
      # written the series-level files yet
      if [[ ! -s "$dir/tvshow.nfo" ]]; then
        write_nfo "$tvshow_nfo" "$f" "$dir/tvshow.nfo" || continue
      fi
      fix_placeholder_poster "$f" "$dir/${base##*/}-poster.jpg"
      ensure_poster "$dir"
      ;;
    *)
      # extraction ran (a probe, or a failed download) but there is no
      # video to pair sidecars with - drop them instead of littering,
      # the NFO the before_dl hook wrote for it included
      if ! media_exists "$base"; then
        rm -f -- "$base"-thumb.* "$base.nfo"
        rm -f -- "$f"
        continue
      fi
      if "$nfo_writer" "$f" "$base.nfo"; then
        echo "drtv-dl: wrote $base.nfo"
      else
        warn "could not turn ${f#"$dest"/} into ${base##*/}.nfo; left as it was"
        continue
      fi
      # films get DR's portrait poster too; episodes carry no poster id
      # and film folders inherit nothing from a series playlist
      poster_url="$(jq -r --arg ph "$placeholder_image" 'if .series then empty
        else ([.thumbnails[]? | select(.id == "poster")
          | .url // "" | select(contains($ph) | not)] | first) // empty
        end' "$f")"
      if [[ -n "$poster_url" && ! -e "$dir/poster.jpg" ]]; then
        fetch_image "$poster_url" "$dir/poster.jpg" || rm -f "$dir/poster.jpg"
      fi
      ;;
  esac
  rm -f -- "$f"
done < <(find -H "$dest" -name '*.info.json' -type f -print0)

# Repeat everything easy to miss in a long scrollback: what arrived on disk,
# and every warning - the script's own and yt-dlp's - once more at the end.
downloaded=0
if [[ -s "$manifest" ]]; then
  downloaded="$(wc -l <"$manifest")"
fi
issues="$(grep -E '^(WARNING|ERROR):' "$errlog" | sort -u || true)"

# Scratch files an interrupted run (this one or an earlier one) left behind.
# Reported, never removed on the script's own initiative: -c does that, and
# only when asked - a .part-Frag file can belong to a second drtv-dl running
# into the same library right now.
leftover_n=0
leftover_bytes=0
while IFS= read -r -d '' f; do
  leftover_n=$((leftover_n + 1))
  leftover_bytes=$((leftover_bytes + $(stat -c %s "$f" 2>/dev/null || echo 0)))
done < <(find_leftovers)

# Broken videos this run or an earlier one set aside. Each is deleted once a
# retry passes; one still there after DR has dropped the episode is the only
# copy left, so it is pointed out rather than cleaned up.
quarantined=0
if [[ -d "$dest/.drtv-broken" ]]; then
  quarantined="$(find "$dest/.drtv-broken" -type f ! -name .ignore | grep -c '' || true)"
fi

{
  echo
  echo "drtv-dl: ---- run summary ----"
  if [[ "$scanned" -gt 0 ]]; then
    echo "drtv-dl: $present of $scanned videos were already on disk"
  fi
  echo "drtv-dl: downloaded $downloaded file(s) in $(fmt_duration $(($(date +%s) - started)))"
  if [[ "$downloaded" -gt 0 ]]; then
    sed 's/^/drtv-dl:   /' "$manifest"
  fi
  if [[ "$leftover_n" -gt 0 ]]; then
    echo "drtv-dl: $leftover_n leftover file(s) from interrupted runs, $(fmt_size "$leftover_bytes") - remove with: drtv-dl -d ${dest} -c"
  fi
  if [[ "$quarantined" -gt 0 ]]; then
    echo "drtv-dl: $quarantined broken video(s) kept in ${dest}/.drtv-broken - each is deleted once a retry downloads a good copy"
  fi
  if [[ ${#warnings[@]} -gt 0 || -n "$issues" || "$status" -ne 0 ]]; then
    echo "drtv-dl: warnings and errors:"
    for w in "${warnings[@]}"; do
      echo "drtv-dl:   warning: $w"
    done
    if [[ -n "$issues" ]]; then
      while IFS= read -r line; do
        echo "drtv-dl:   yt-dlp: $line"
      done <<<"$issues"
    fi
    if [[ "$status" -ne 0 ]]; then
      echo "drtv-dl:   yt-dlp exited with status $status - some downloads may have failed"
    fi
  else
    echo "drtv-dl: no warnings"
  fi
} >&2

if [[ "$status" -eq 0 && ("$broken_n" -gt 0 || "$rename_failed" == 1) ]]; then
  status=1
fi
exit "$status"
