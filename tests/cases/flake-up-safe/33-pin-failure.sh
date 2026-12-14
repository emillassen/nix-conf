#!/usr/bin/env bash
# A revision that could not be pinned was never built, so it has no verdict.
#
# `nix flake lock --override-input` fetches the revision it pins, and fails when
# that fetch does (a network blip, a rate limit). try_cand used to go through
# try_state, which cannot tell a failed compose from a failed build, so the
# candidate was cached as "bad" and the bisect settled on an older revision
# while claiming it was the newest that builds. It is an unresolved candidate:
# walked past, and reported as possibly newer.
. "${TESTS_DIR:?}/lib/harness.sh"
. "$TESTS_DIR/lib/sim-flake.sh"
test_init "flake-up-safe: a failed pin is not a failed build"

use_stubs nix git curl gh

sim_init
T=1767225600
BASE="$(hexrev base)" TIP="$(hexrev tip)"
YDAY="$(hexrev yesterday)" OLDER="$(hexrev two-days-back)"
sim_input hm org/hm main "$BASE" "$((T - 10 * 86400))" "$TIP" "$T"
sim_write
sim_gh_day org/hm "$(date -u -d "@$((T - 86400))" +%F)" "$YDAY"
sim_gh_day org/hm "$(date -u -d "@$((T - 2 * 86400))" +%F)" "$OLDER"
printf 'hm@%s\n' "$YDAY" >"$FLAKE_SIM/pin-fail"
sim_verdict <<EOF
grep -qx "hm=$TIP" && exit 1
exit 0
EOF
run_flake_up_safe -f "$FLAKE" -d 5
assert_exit "exits 0" 0
assert_eq "it settles on what it could build" "$OLDER" "$(lock_rev hm)"
assert_contains "the failed pin is named as such" "$STDOUT" "(could not pin; skipping)"
assert_contains "and the result says a newer candidate went unchecked" "$STDOUT" \
  "1 newer candidate(s) could not be resolved"
