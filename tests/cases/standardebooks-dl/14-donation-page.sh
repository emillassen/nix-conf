#!/usr/bin/env bash
# The site answers a logged-out download with 200 and a donation page, whose
# meta refresh carries a download-token; only the URL with the token serves the
# file. The page must be followed, must not be filed as a book, and must not be
# counted: the site records only the files it serves.
. "${TESTS_DIR:?}/lib/harness.sh"
. "$TESTS_DIR/lib/se.sh"
test_init "standardebooks-dl: donation page"

token="1798221933.fe4a157eb3b956e4"
page="$TMP/page.html"
write_page() {
  {
    printf '<?xml version="1.0" encoding="utf-8"?>\n<!DOCTYPE html>\n'
    printf '<html xmlns="http://www.w3.org/1999/xhtml" lang="en-US">\n<head>\n'
    printf '<title>Your Download Has Started!</title>\n%s\n</head>\n' "$1"
    printf '<body><a href="/honeypot">x</a></body>\n</html>\n'
  } >"$page"
}

# --- a whole book, every format behind the page --------------------------------
se_init
write_page "<meta http-equiv=\"refresh\" content=\"0; url=/elsewhere/x.epub?download-token=$token\" />"
# Ahead of se_book's own lines, so ?source=download meets the page first.
printf 'https://standardebooks.org/ebooks/*[?]source=download\t200\t@%s\n' "$page" >>"$CURL_MAP"
se_book milne/now-we-are-six "Milne, A. A." "Now We Are Six"
se_sitemap
run_sedl -d "$SE_LIB"

assert_exit "exits 0" 0
assert_contains "the book is downloaded" "$STDOUT" "[1/1] downloaded:"
assert_contains "without warnings" "$STDERR" "no warnings"
dir="$SE_LIB/Milne, A. A/Now We Are Six"
assert_file_exists "the epub landed" "$dir/Now We Are Six.epub"
for ext in .azw3 .kepub.epub .advanced.epub; do
  assert_file_contains "$ext is the file, not the page" "$dir/Now We Are Six$ext" "other format"
done
assert_eq "each file costs one download, the page none" 4 "$(grep -c '' "$(quota_ledger)")"
assert_eq "the token is put on our own URL" 4 \
  "$(grep -c "^https://standardebooks.org/ebooks/milne/now-we-are-six/downloads/.*?download-token=$token\$" "$STUBLOG/curl-urls.log")"
assert_eq "nothing else on the page is followed" 0 \
  "$(grep -cE 'honeypot|elsewhere' "$STUBLOG/curl-urls.log" || true)"

# --- a page that leads nowhere ---------------------------------------------------
se_init
write_page ""
printf 'https://standardebooks.org/ebooks/*[?]*\t200\t@%s\n' "$page" >>"$CURL_MAP"
SE_SLUGS=(milne/now-we-are-six)
se_sitemap
run_sedl -d "$SE_LIB"
assert_contains "a page without a token is a failure" "$STDOUT" "[1/1] failed:"
assert_contains "that says what happened" "$STDERR" "a web page instead of"
assert_eq "and costs no quota" 0 "$(grep -c '' "$(quota_ledger)" || true)"

# --- a token that is never accepted -----------------------------------------------
se_init
write_page "<meta http-equiv=\"refresh\" content=\"0; url=/x?download-token=$token\" />"
printf 'https://standardebooks.org/ebooks/*[?]*\t200\t@%s\n' "$page" >>"$CURL_MAP"
SE_SLUGS=(milne/now-we-are-six)
se_sitemap
run_sedl -d "$SE_LIB"
assert_contains "gives up instead of looping" "$STDOUT" "[1/1] failed:"
assert_eq "after the first request and three tokens" 4 \
  "$(grep -c '/downloads/' "$STUBLOG/curl-urls.log")"
