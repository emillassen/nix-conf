#!/usr/bin/env bash
# The lock --apply holds while it rereads and replaces the history. With
# HIST_FCNTL_LOCK, zsh takes an fcntl lock on the file itself, and an fcntl lock
# belongs to the process: closing *any* descriptor for the file releases it. The
# reread used to open the file a second time and close it, so the lock was gone
# before the replace, and a shell's append in between was overwritten.
#
# Checked from a second process, the way zsh would see it, and without zsh
# itself, which the end-to-end case needs.
. "${TESTS_DIR:?}/lib/harness.sh"
test_init "history-cleanup: the lock survives the reread"
require_tool python3

CLEAN="$REPO_DIR/.agents/skills/history-cleanup/scripts/clean-history.py"
hist="$TMP/zsh_history"
printf ': 1700000000:0;echo one\n: 1700000001:0;echo two\n' >"$hist"

# Prints what the reread returned, then whether another process could take the
# lock afterwards ("free") or not ("held").
out="$("$REALBIN/python3" -I -B -c '
import fcntl, importlib.util, os, subprocess, sys
spec = importlib.util.spec_from_file_location("ch", sys.argv[1])
ch = importlib.util.module_from_spec(spec); spec.loader.exec_module(ch)
path = sys.argv[2]
probe = ("import fcntl, os, sys\n"
         "fd = os.open(sys.argv[1], os.O_RDWR)\n"
         "try:\n"
         "    fcntl.lockf(fd, fcntl.LOCK_EX | fcntl.LOCK_NB); print(\"free\")\n"
         "except OSError:\n"
         "    print(\"held\")\n")
with ch.history_lock(path) as fd:
    text = ch.read_fd(fd)
    print(repr(text))
    sys.stdout.flush()
    subprocess.run([sys.executable, "-I", "-c", probe, path])
' "$CLEAN" "$hist")"

assert_contains "the reread returns the whole file" "$out" "echo one\\n: 1700000001:0;echo two\\n"
assert_eq "and the lock is still held after it" "held" "${out##*$'\n'}"
assert_file_missing "the .LOCK file goes with the lock" "$hist.LOCK"

# --apply rereads through the locked descriptor, not by opening the file again.
# (The end-to-end case needs zsh; this keeps the route itself pinned without it.)
assert_contains "--apply rereads through the lock's descriptor" \
  "$(cat "$CLEAN")" "with history_lock(path) as fd:"$'\n'"        current = read_fd(fd)"
