# Secrets re-key: runbook for TODO item 1

This is the step-by-step for Phase 1 of [`yubikey-plan.md`](yubikey-plan.md), which has the reasoning behind it. Today the single age key at `~/.config/sops/age/keys.txt` is readable by every process emil runs, it is the only recipient of every secret (`luks.yaml` included), and every old ciphertext of those files is public. When this runbook is done, a root-only machine key decrypts at boot, an offline backup key is the recovery path, both are post-quantum, and each credential the old key could reveal has been replaced, so what it opens in git history no longer works anywhere.

Each phase ends with a gate. Do not start the next phase until the gate passes. Every gate is built to fail when its step failed: a decrypt test uses exactly one identity, a password test checks the typed password against the hash itself rather than through PAM (fingerprint login is `sufficient` in both `login` and `sudo`, and SDDM logs in automatically), and nothing counts as passed on an exit status alone where a wrong result can also exit 0.

Reviewed by Codex (gpt-6.3-astra, high effort) on 2026-12-20; its five blockers and six should-fix findings are folded in. Reviewed again on 2026-12-22 by Claude and Codex (medium effort): the sops steps of Phases C and E were run with throwaway keys and work as written, and the lost backup key, the gates that could pass on a failed step and the recovery instructions were corrected. Nothing that needs sudo, Bitwarden, the NAS or the real disk has been run.

## Checked against the pinned versions (2026-12-20)

| Claim the plan rests on                                                               | Checked how                                                                                                      |
| ------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------- |
| `age-keygen` makes post-quantum (`age1pq1…`) keys by default, `-o` writes 0600        | age 1.4.0, `cmd/age-keygen/keygen.go`                                                                            |
| The sops CLI encrypts to and decrypts with them                                       | sops 3.13.3, `age/keysource.go`: `age1pq1` recipients, `AGE-SECRET-KEY-PQ-1` identities                          |
| sops-nix decrypts with them at activation                                             | sops-nix `c60841d` and `031cadb`: `sops-install-secrets` builds against sops 3.13.3 and age 1.3.1                |
| sops loads only the identity it is given when `HOME=/var/empty` and nothing else set  | `age/keysource.go` 243–258, 323–379: inline key, key file, key command, `$XDG_CONFIG_HOME`/`~/.config`, `~/.ssh` |
| A decrypt with no matching identity exits 128                                         | `cmd/sops/codes/codes.go` (`CouldNotRetrieveKey`), `cmd/sops/common/common.go` 88                                |
| `updatekeys` keeps the data key; `rotate` makes a new one                             | `cmd/sops/subcommand/updatekeys/updatekeys.go`, `cmd/sops/rotate.go`                                             |
| Secrets for users are decrypted before users are set up                               | the generated `activate`: `setupSecretsForUsers`, then `users`; `useSystemdActivation` is off                    |
| A missing hash file locks the account only with `mutableUsers = false`                | `update-users-groups.pl` 241–247, 299–300                                                                        |
| Perl's `crypt` checks a yescrypt hash on this host                                    | tried with a throwaway hash: right password matches, wrong one does not                                          |
| The Bitwarden CLI calls (`get template item`, type 2 secure note, `encode`, `create`) | Bitwarden CLI 2026.11.2 source (Codex)                                                                           |

## Decisions to confirm before starting

1. **Bitwarden holds the machine key as well as the backup key**, as `fw13-age-machine` and `fw13-age-backup`. A reinstall then writes the machine key straight into place, with no re-keying commit before `nixos-install`. This adds no exposure, since the backup key already opens everything.
2. **Editing smb.yaml and system.yaml goes through sudo**: `SOPS_AGE_KEY_CMD="sudo cat /var/lib/sops-nix/key.txt"`. Be clear about what that means: for the length of an edit, the machine key is handed to a sops process running as emil, so something already running as emil could read it then. That is still far better than today (a file readable at any time, with no prompt), but it is not "root only". The stricter alternative is to edit as root (`sudo -E sops edit …`, with the editor running as root too). **Recommended: the sudo key command**, for the two or three edits a year. `luks.yaml` is encrypted to the backup key only, so editing it needs the backup key from Bitwarden.

## Helpers

Every phase below runs in a bash shell from the dev shell (`nix develop -c bash`, not zsh), with these pasted in first, and again after every reboot. They make a decrypt test use exactly one identity: no home directory, no XDG config, no SSH keys, no key command unless it is the one being tested.

```bash
set -o pipefail
SOPS="$(command -v sops)"; YQ="$(nix build --no-link --print-out-paths nixpkgs#yq-go)/bin/yq"
# Always a fresh directory, never an inherited $d. /tmp is tmpfs, so a reboot
# empties it; mktemp makes it 0700.
if d="$(mktemp -d /tmp/rekey.XXXXXX)" && [ -x "$YQ" ] && [ -x "$SOPS" ]; then echo "scratch: $d"; else echo "STOP: helpers not ready"; fi

# same LABEL A B: both read, and equal. Two failed reads are both empty, which a
# bare [ "$(a)" = "$(b)" ] calls a match.
same() { if [ -n "$2" ] && [ "$2" = "$3" ]; then echo "ok    $1"; else echo "FAIL  $1"; return 1; fi; }

iso() { env -i PATH="$PATH" HOME=/var/empty TERM="${TERM:-dumb}" EDITOR="${EDITOR:-nano}" "$@"; }
with_file()    { local k="$1"; shift; iso SOPS_AGE_KEY_FILE="$k" "$SOPS" "$@"; }                       # as emil
with_machine() { iso SOPS_AGE_KEY_CMD="sudo cat /var/lib/sops-nix/key.txt" "$SOPS" "$@"; }             # as emil, key via sudo
as_root()      { local k="$1"; shift; sudo env -i PATH="$PATH" HOME=/var/empty SOPS_AGE_KEY_FILE="$k" "$SOPS" "$@"; }

# check yes|no FILE CMD... : "yes" wants exit 0, "no" wants 128 (no key); anything else stops.
check() {
  local want="$1" f="$2" rc=0; shift 2
  "$@" decrypt "$f" >/dev/null 2>"$d/err" || rc=$?
  case "$want:$rc" in
  yes:0 | no:128) echo "ok    $want  $f" ;;
  *) echo "FAIL  wanted $want, got exit $rc: $f"; cat "$d/err"; return 1 ;;
  esac
}

# The full recipient set of a sops file, and what it should be. "other" counts
# every non-age key type (PGP, KMS, key groups...), which must be none.
recips() { "$YQ" -o=json '.sops' "$1" | jq -c '{age: ([.age[]?.recipient] | sort), other: ([.pgp, .kms, .gcp_kms, .azure_keyvault, .hckms, .hc_vault, .key_groups] | map(select(. != null and . != [])) | length)}'; }
want()   { jq -cn '{age: ($ARGS.positional | sort), other: 0}' --args "$@"; }
pubkey() { "$YQ" ".keys[] | select(anchor == \"$1\")" .sops.yaml; }   # a public key from .sops.yaml

# The one post-quantum recipient an identity file yields, or failure.
pq_of() { local r; r="$(age-keygen -y "$1")" || return 1; [[ "$r" =~ ^age1pq1[0-9a-z]+$ ]] || return 1; printf '%s\n' "$r"; }

# Typed password against a hash, without PAM and without echo: the hash sops
# would install (pwcheck sops) or the one in force now (pwcheck shadow), read
# as root and never copied anywhere. Prints MATCH, or NO MATCH and exits 1.
pwcheck() {
  sudo perl -e '
    my $h;
    if ($ARGV[0] eq "shadow") { open my $f, "<", "/etc/shadow" or die; while (<$f>) { $h = (split /:/)[1] if /^emil:/ } }
    else { open my $f, "<", "/run/secrets-for-users/emil_password_hash" or die; chomp($h = <$f>) }
    $h //= "";
    open my $t, "+<", "/dev/tty" or die; $t->autoflush(1); print $t "password: ";
    $SIG{INT} = $SIG{TERM} = sub { system "stty echo </dev/tty"; exit 130 };
    system("stty -echo </dev/tty") == 0 or die "cannot turn echo off";
    my $p = <$t>; system "stty echo </dev/tty"; print $t "\n"; chomp($p //= "");
    if (length $h > 3 && (crypt($p, $h) // "") eq $h) { print "MATCH\n" } else { print "NO MATCH\n"; exit 1 }' "$1"
}

# The backup key from Bitwarden into this shell's $d. Every reboot loses it.
restore_backup() {
  (
    umask 077
    BW_SESSION="$(bw unlock --raw)" && [ -n "$BW_SESSION" ] || exit 1
    export BW_SESSION
    bw sync >/dev/null && bw get notes fw13-age-backup >"$d/backup.txt"
  ) || { echo "FAIL  could not read the backup key"; return 1; }
  bw lock >/dev/null
  same "backup key restored" "$(pq_of "$d/backup.txt")" "$(pubkey backup)"
}

# A new login to the NAS: every NAS mount goes first, since the shares can share
# one SMB session. Stops the .mount units; umount on an idle share would take
# the automount itself away. A busy share fails here instead of passing on its
# old mount.
nas_login() {
  sudo systemctl stop 'mnt-*.mount' || { echo "FAIL  a share is busy"; return 1; }
  if findmnt -t cifs >/dev/null; then echo "FAIL  a NAS share is still mounted"; return 1; fi
  timeout 30 ls "/mnt/$1" >/dev/null && findmnt -n -t cifs "/mnt/$1" || { echo "FAIL  /mnt/$1 did not mount"; return 1; }
  echo "ok    fresh NAS login"
}

# boot_gate SHARE: run after a reboot. The exit timestamp is the proof that the
# validator ran: a unit that never ran, or does not exist, also shows
# Result=success and ExecMainStatus=0.
boot_gate() {
  local u=sops-secrets-validation ran
  same "booted the newest generation" "$(readlink -f /run/booted-system)" "$(readlink -f /nix/var/nix/profiles/system)" || return 1
  ran="$(systemctl show $u -p ExecMainExitTimestampMonotonic --value)"
  [ "${ran:-0}" -gt 0 ] || { echo "FAIL  the validator did not run"; return 1; }
  same "validator result" "$(systemctl show $u -p Result --value):$(systemctl show $u -p ExecMainStatus --value)" success:0 || return 1
  sudo test -s /run/secrets/rendered/smb-credentials || { echo "FAIL  no rendered SMB credentials"; return 1; }
  nas_login "$1" || return 1
  echo "BOOT GATE PASSED"
}
```

A gate passes only when its last line, `... PASSED`, prints. The gates run in a `( set -e; ... )` subshell, so the first failure ends them without closing the shell.

## Phase A: inventory (changes nothing)

Start from a clean tree: commit any pending `flake.lock` or package bumps on their own, `nix flake check -v`, `nh os boot`, and boot them before Phase C. `nh` builds the dirty tree, so otherwise unrelated updates share a boot test with the new key, and a secrets-only commit does not reproduce what was tested.

```bash
# Every account, group and membership that exists now, against the
# users-groups.json the activation applies (extraGroups already merged in).
# Phase F makes that file the only source, so whatever only exists here
# disappears then. Checked 2026-12-22: both print nothing.
(
  set -eo pipefail
  J="$(grep -o '/nix/store/[^ ]*users-groups.json' /run/current-system/activate | head -n1)"
  getent passwd | cut -d: -f1 | sort >"$d/users.now"
  jq -r '.users[].name' "$J" | sort >"$d/users.decl"
  getent group | gawk -F: '{n = split($4, m, ","); asort(m); s = ""; for (i = 1; i <= n; i++) s = s (i > 1 ? "," : "") m[i]; print $1 ":" s}' | sort >"$d/groups.now"
  jq -r '.groups[] | "\(.name):\(.members | sort | join(","))"' "$J" | sort >"$d/groups.decl"
  for f in users.now users.decl groups.now groups.decl; do [ -s "$d/$f" ]; done
  comm -23 "$d/users.now" "$d/users.decl"
  diff "$d/groups.decl" "$d/groups.now" || true
  echo "INVENTORY READ"
)

# The LUKS volume: which device, which keyslots and tokens are in use.
dev="$(sudo cryptsetup status crypted | awk '/device:/ {print $2}')"; echo "$dev"
sudo cryptsetup luksDump "$dev" | sed -n '/^Keyslots:/,$p'

# The current key really is the one in Bitwarden.
export BW_SESSION="$(bw unlock --raw)"
(
  set -e
  same "bitwarden key = .sops.yaml key" "$(bw get notes fw13-age-key | age-keygen -y)" "$(pubkey emil)"
  same "local key = .sops.yaml key" "$(age-keygen -y ~/.config/sops/age/keys.txt)" "$(pubkey emil)"
  echo "PHASE A KEYS PASSED"
)
```

Also: have the installer USB to hand, and the offline encrypted USB. Write down whether a LUKS header backup (`cryptsetup luksHeaderBackup`) or a disk image of this laptop exists anywhere. Either one still opens with the old passphrase after Phase G, so it has to be found now.

**Gate:** `INVENTORY READ` prints with nothing above it, or every line they print is declared in the config before Phase F. Exactly one passphrase keyslot and no tokens, or you know what each extra one is. `PHASE A KEYS PASSED`.

## Phase B: make the two new keys

```bash
sudo install -d -m 700 -o root -g root /var/lib/sops-nix
sudo sh -c 'umask 077; age-keygen -o /var/lib/sops-nix/key.txt'
(umask 077; age-keygen -o "$d/backup.txt")
MACHINE="$(sudo cat /var/lib/sops-nix/key.txt | pq_of /dev/stdin)" && BACKUP="$(pq_of "$d/backup.txt")" &&
  [ -n "$MACHINE" ] && [ -n "$BACKUP" ] && [ "$MACHINE" != "$BACKUP" ] && echo "two distinct post-quantum keys"
```

Into Bitwarden as secure notes. The identity reaches jq on a file descriptor, never in a command line where `ps` would show it, and the template comes in on stdin:

```bash
upload() {   # upload NAME, with the identity on fd 3
  bw get template item |
    jq --rawfile n /dev/fd/3 --arg name "$1" '.type = 2 | .secureNote = {type: 0} | .name = $name | .notes = ($n | rtrimstr("\n")) | .login = null' |
    bw encode | bw create item >/dev/null
}
upload fw13-age-machine 3< <(sudo cat /var/lib/sops-nix/key.txt)
upload fw13-age-backup 3<"$d/backup.txt"
bw sync
```

Copy `$d/backup.txt` onto the offline encrypted USB. Keep `$d/backup.txt` itself until Phase E is done (it is in tmpfs, so a reboot loses it; `restore_backup` gets it back once Phase C has put its public key in `.sops.yaml`).

**Gate:**

```bash
(
  set -e
  same "bitwarden machine key" "$(bw get notes fw13-age-machine | pq_of /dev/stdin)" "$MACHINE"
  same "bitwarden backup key" "$(bw get notes fw13-age-backup | pq_of /dev/stdin)" "$BACKUP"
  same "usb backup key" "$(pq_of /path/on/the/usb/backup.txt)" "$BACKUP"
  echo "PHASE B PASSED"
)
bw lock; unset BW_SESSION   # bw cannot clear the variable in this shell itself
```

An empty answer from a failed read cannot pass: `pq_of` refuses anything that is not one `age1pq1` recipient, and `same` refuses an empty value.

## Phase C: the new keys beside the old one, and boot on the machine key

Code changes (Claude makes them, in one commit):

- `.sops.yaml`: keys `&machine` and `&backup` (the two values above) next to `&emil`. `smb.yaml` and `system.yaml` go to `emil, machine, backup`; `luks.yaml` goes to `emil, backup`.
- `nixos/common/sops.nix`: `keyFile = "/var/lib/sops-nix/key.txt";` and `sshKeyPaths = [ ];` stated explicitly.
- `scripts/pre-install-secrets.sh`, in the same commit, because from now on the old install path writes the key to the wrong place: `fetch` reads `fw13-age-backup` and `fw13-age-machine`, checks that each one's public key is exactly its own `.sops.yaml` anchor (`backup`, `machine`; not a substring of the file), decrypts `luks.yaml` with the backup key alone and proves the machine key alone opens `system.yaml` and `smb.yaml` (all through an isolated environment like the helpers'), refuses an empty value, a hash that does not start with `$y$`, and a LUKS passphrase that is not a single line or that starts with `-` (disko passes it through `echo -n`), and stages only the machine key (`/tmp/fw13-age-machine.txt`) and the LUKS passphrase (`/tmp/secret.key`). It also accepts an API-key login (`BW_CLIENTID`/`BW_CLIENTSECRET`, then `bw unlock`), because the Bitwarden CLI cannot do FIDO2 two-step login (TODO item 2), and its `nix-shell` fallback takes its tools from the flake's nixpkgs. `install` writes the machine key to `/mnt/var/lib/sops-nix/key.txt` (root, 0700 directory, 0600 file).
- `secrets/README.md`, `README.md`, the Secrets section of `AGENTS.md` and the uid comment in `nixos/configuration.nix`, in the same commit: they are the reinstall instructions, and the old ones are wrong from here on.

Re-encrypt, with the old key alone:

```bash
(
  set -e
  with_file ~/.config/sops/age/keys.txt updatekeys -y secrets/smb.yaml secrets/system.yaml secrets/luks.yaml
  MACHINE="$(pubkey machine)" BACKUP="$(pubkey backup)" EMIL="$(pubkey emil)"
  for f in smb system; do same "recipients $f" "$(recips secrets/$f.yaml)" "$(want "$EMIL" "$MACHINE" "$BACKUP")"; done
  same "recipients luks" "$(recips secrets/luks.yaml)" "$(want "$EMIL" "$BACKUP")"
  for f in smb system; do check yes secrets/$f.yaml as_root /var/lib/sops-nix/key.txt; done
  check no secrets/luks.yaml as_root /var/lib/sops-nix/key.txt
  for f in smb system luks; do check yes secrets/$f.yaml with_file "$d/backup.txt"; done
  echo "PHASE C RE-ENCRYPTION PASSED"
)
```

Test the install script against a throwaway target, both halves. `install` runs in a private mount namespace: a tmpfs mounted over the real `/mnt` would hide the NAS automounts from everything else, and whatever wrote to a share meanwhile would land in the tmpfs.

```bash
install_test() (
  set -e
  dev="$(sudo cryptsetup status crypted | awk '/device:/ {print $2}')"; [ -b "$dev" ]
  ./scripts/pre-install-secrets.sh fetch
  sudo cryptsetup open --test-passphrase --key-file /tmp/secret.key "$dev"; echo "ok    staged LUKS passphrase opens the disk"
  sudo unshare --mount bash -euc '
    mount -t tmpfs -o size=16m,mode=755 tmpfs /mnt
    "$1" install
    [ "$(stat -c "%a %U:%G" /mnt/var/lib/sops-nix)" = "700 root:root" ]
    [ "$(stat -c "%a %U:%G" /mnt/var/lib/sops-nix/key.txt)" = "600 root:root" ]
    cmp /mnt/var/lib/sops-nix/key.txt /var/lib/sops-nix/key.txt
  ' _ "$PWD/scripts/pre-install-secrets.sh"
  for f in /tmp/fw13-age-machine.txt /tmp/secret.key; do [ ! -e "$f" ]; done
  echo "INSTALL TEST PASSED"
)
install_test
```

If it stops before the last line, remove `/tmp/fw13-age-machine.txt` and `/tmp/secret.key` by hand: the second is the disk passphrase in plain text.

Then `nix flake check -v`, commit, and:

```bash
nh os boot      # not switch: the running generation stays as the fallback
systemctl reboot
```

**Gate (after the reboot):**

```bash
boot_gate <a share>      # nothing may be using a NAS share
journalctl -b -g 'sops-install-secrets|password file|failed to decrypt' --no-pager   # nothing alarming
```

**Rollback:** the previous generation in the boot menu. The old key is still in place and still a recipient.

## Phase D: show the old key is no longer needed

Move it out of the home directory, to a root-only place, rather than renaming it beside itself (which would leave it readable):

```bash
sudo install -d -m 700 -o root -g root /root/sops-old
sudo mv ~/.config/sops/age/keys.txt /root/sops-old/keys.txt
systemctl reboot
```

**Gate:** after the reboot, the Phase C gate again. A reboot, not a switch: `/run/secrets` starts empty then, so the validator cannot pass on files a previous activation left behind.

A generation from before Phase C looks for the key in the old place. To boot one, first `sudo install -m 600 -o emil -g users /root/sops-old/keys.txt ~/.config/sops/age/keys.txt` (the directory may need making again).

## Phase E: drop the old key and rotate the data keys

From here on, the old key no longer opens anything new. Code changes:

- `.sops.yaml`: remove `&emil` everywhere.
- `flake.nix` dev shell: `SOPS_AGE_KEY_CMD = "sudo cat /var/lib/sops-nix/key.txt";` (decision 2), and `yq-go` in its packages.

`$d` did not survive the reboots, so paste the helpers again and get the backup key back first. Without it the run below stops halfway:

```bash
restore_backup
```

Then a positive control: the old key, alone, still opens a file from before this phase. Otherwise the "old key opens nothing" test at the end proves nothing.

```bash
check yes secrets/smb.yaml as_root /root/sops-old/keys.txt
```

Then all of it in one fail-fast run. If it stops before its last line, `git restore secrets/smb.yaml secrets/system.yaml secrets/luks.yaml` puts back the Phase C files, and the run starts over:

```bash
(
  set -euo pipefail
  for f in smb system luks; do grep -o 'ENC\[[^]]*\]' "secrets/$f.yaml" | sort > "$d/$f.before"; done
  with_machine updatekeys -y secrets/smb.yaml secrets/system.yaml
  with_file "$d/backup.txt" updatekeys -y secrets/luks.yaml
  with_machine rotate -i secrets/smb.yaml
  with_machine rotate -i secrets/system.yaml
  with_file "$d/backup.txt" rotate -i secrets/luks.yaml
  # updatekeys only rewraps the data key; rotate re-encrypts every value under a
  # new one. So no ciphertext from before may survive in any file.
  for f in smb system luks; do
    grep -o 'ENC\[[^]]*\]' "secrets/$f.yaml" | sort > "$d/$f.after"
    [ -s "$d/$f.before" ]; [ -s "$d/$f.after" ]
    kept="$(comm -12 "$d/$f.before" "$d/$f.after")"
    [ -z "$kept" ] || { echo "rotate left old ciphertext in $f"; exit 1; }
  done
  echo "ROTATION PASSED"
)
```

**Gate:**

```bash
(
  set -e
  MACHINE="$(pubkey machine)" BACKUP="$(pubkey backup)"
  for f in smb system; do same "recipients $f" "$(recips secrets/$f.yaml)" "$(want "$MACHINE" "$BACKUP")"; done
  same "recipients luks" "$(recips secrets/luks.yaml)" "$(want "$BACKUP")"
  for f in smb system; do check yes secrets/$f.yaml as_root /var/lib/sops-nix/key.txt; done
  check no secrets/luks.yaml as_root /var/lib/sops-nix/key.txt
  for f in smb system luks; do check yes secrets/$f.yaml with_file "$d/backup.txt"; done
  for f in smb system luks; do check no secrets/$f.yaml as_root /root/sops-old/keys.txt; done
  echo "PHASE E PASSED"
)
```

Then `nix flake check -v`, commit, `nh os boot`, reboot, and the Phase C gate.

## Phase F: `users.mutableUsers = false`

The reasoning is in `yubikey-plan.md` (Phase 1, after the table). This is the phase that can lock emil out, and the boot menu does not reliably undo it: a generation from before still has `mutableUsers = true`, which keeps whatever `/etc/shadow` holds, including a `!` written by a failed activation.

Before changing anything:

```bash
# Both must match the password you use now.
pwcheck shadow   # MATCH
pwcheck sops     # MATCH
```

If only `sops` says `NO MATCH`, the sops value is stale. Do not use Phase G's login step for that: `mutableUsers` is still true, so a switch leaves `/etc/shadow` alone and the two would differ. Hash the password you use **now** (`mkpasswd -m yescrypt`), put it in with `with_machine edit secrets/system.yaml`, `nh os switch`, and run both checks again. The new password comes in Phase G.

Code change: `users.mutableUsers = false;` in `nixos/configuration.nix`. `nix flake check -v`, commit. Then, with a root shell open on a second TTY (Ctrl+Alt+F3, log in, `sudo -i`, and leave it there):

```bash
nh os test        # activates now, does not touch the boot default
sudo getent shadow emil | cut -d: -f2 | cut -c1-3   # $y$ (not !)
pwcheck shadow   # MATCH
```

Then a password login on a fresh TTY (Ctrl+Alt+F4) and the lock screen, both with the password typed and not the finger. Only then:

```bash
nh os boot
systemctl reboot
```

**Gate (after the cold boot):** the three `$y$` / `pwcheck` checks again, `sudo passwd -S root` shows `L`, and the Phase C gate. Open a new root shell on a second TTY for Phase G.

**If emil is locked out anyway:** boot the installer USB, `cryptsetup open <device> crypted`, `mount /dev/mapper/crypted /mnt`, `mount <ESP> /mnt/boot`. Then, by cause:

- **The machine key is missing or damaged.** Put a key at `/mnt/var/lib/sops-nix/key.txt` (root, 0600, directory 0700) _before_ `nixos-enter`. The machine key is only in Bitwarden; the offline USB holds the **backup** key, which opens `system.yaml` too and works in that place until the machine key is back. `nixos-enter --root /mnt` runs the activation, which writes the hash from sops again. It ignores a failed activation, so check: `getent shadow emil` must show `$y$`, not `!`.
- **The hash itself is wrong.** `nixos-enter --root /mnt`, `passwd emil`, then boot a generation from Phase E: it still has `mutableUsers = true` and keeps that password. A Phase F generation would overwrite it from sops at boot. Write down the number of the Phase E generation before starting this phase (`nixos-rebuild list-generations`).

## Phase G: change the secret values

This is what ends the exposure. Each credential the old key can read in history gets replaced, and each one is checked where it is used. Do them in this order, with `nix flake check -v` before each commit. Paste the helpers again and run `restore_backup` first: Phase F's reboot emptied `$d`, and the LUKS step needs the backup key.

**Login password.** A new password, not used anywhere else. With the root shell open:

```bash
mkpasswd -m yescrypt        # in another terminal, closed afterwards: type the new password, copy the hash
with_machine edit secrets/system.yaml    # replace emil_password_hash with that hash
nh os switch
pwcheck shadow   # MATCH with the new password
```

Then a TTY login and the lock screen with the new password typed. Commit. Note: booting a generation from Phase F up to now reinstalls the old hash, since with `mutableUsers = false` every generation carries its own. That is a way back, and also a reason the old password must not be reused. Phase H removes those generations.

**SMB password.** Change it on the NAS first, then:

```bash
with_machine edit secrets/smb.yaml     # smb_password; the username stays
nh os switch
nas_login <a share>    # every share down first, so this logs in with the new password
```

Close anything using a share first. If other devices log in with the same NAS account, change it there too. Commit. The username does not change; it was never the secret part.

**LUKS passphrase.** Last, because it touches boot. A new slot is added beside the working one, checked, booted, and only then is the old one removed:

```bash
luks_slots() { sudo cryptsetup luksDump --dump-json-metadata "$dev" | jq -r '.keyslots | keys | join(" ")'; }
try_slot()   { sudo cryptsetup open --test-passphrase --tries 1 --key-slot "$1" "$dev" && echo "ok    slot $1"; }

dev="$(sudo cryptsetup status crypted | awk '/device:/ {print $2}')"; echo "$dev"
luks_slots                 # must match Phase A; stop if not
OLD=                       # the slot in use, as a number
try_slot "$OLD"            # type the current passphrase: it really is this slot's
sudo cryptsetup luksAddKey "$dev"    # asks for the current passphrase, then the new one twice
luks_slots
NEW=                       # the slot that appeared
```

The new passphrase must differ from the old one, be a single line, and not start with `-` (disko passes it through `echo -n`). Write `OLD` and `NEW` on paper: the shell loses them at the reboot.

```bash
with_file "$d/backup.txt" edit secrets/luks.yaml             # luks_key = the new passphrase
# The exact bytes disko will hand to cryptsetup must open the new slot:
with_file "$d/backup.txt" decrypt --extract '["luks_key"]' secrets/luks.yaml | (p="$(cat)"; echo -n "$p") |
  sudo cryptsetup open --test-passphrase --key-slot "$NEW" --key-file=- "$dev" && echo "luks.yaml opens slot $NEW"
```

Commit, push (so the encrypted record of the new passphrase is off this machine), then a cold boot typing the new passphrase. Only after that, with the helpers and the two functions above pasted again:

```bash
dev="$(sudo cryptsetup status crypted | awk '/device:/ {print $2}')"; OLD= NEW=    # the numbers from paper
(
  set -e
  # One test per line: set -e ignores a failure in the middle of an && chain.
  [ -b "$dev" ]
  [[ "$OLD" =~ ^[0-9]+$ ]]
  [[ "$NEW" =~ ^[0-9]+$ ]]
  [ "$OLD" != "$NEW" ]
  try_slot "$NEW"                              # the NEW passphrase
  sudo cryptsetup luksKillSlot "$dev" "$OLD"   # asks for a passphrase that stays: the NEW one
  left="$(luks_slots)"; echo "slots left: $left"
  [[ " $left " != *" $OLD "* ]]
  [[ " $left " == *" $NEW "* ]]
  try_slot "$NEW"                              # the NEW passphrase, again
  # The OLD passphrase. Exit 2 is "wrong passphrase"; any other failure (a wrong
  # device is 4) proves nothing.
  rc=0; sudo cryptsetup open --test-passphrase --tries 1 "$dev" || rc=$?
  [ "$rc" = 2 ]
  echo "LUKS PASSED"
)
```

If a header backup or disk image turned up in Phase A, destroy it now, or it still opens with the old passphrase. If a copy may be out of your hands, removing the slot is not enough: the volume key is unchanged, and an old header with the old passphrase still yields it. Only `cryptsetup reencrypt` ends that.

## Phase H: clean up

In this order: nothing old goes until the new path has been tested against the final files.

1. `install_test` from Phase C (paste it again), now with the new passphrase.
2. The offline USB copy still opens everything: `for f in smb system luks; do check yes secrets/$f.yaml with_file /path/on/the/usb/backup.txt; done`.
3. Shred the old key: `sudo shred -u /root/sops-old/keys.txt && sudo rmdir /root/sops-old`, and `rmdir ~/.config/sops/age ~/.config/sops` if they are empty. Generations from before Phase C can no longer decrypt after this. (On an SSD `shred` does not prove the bytes are gone; the changed values are what makes the key worthless.)
4. Delete the Bitwarden item `fw13-age-key`, from the trash as well (`bw delete item <id> --permanent`).
5. After a few days on the final generation, delete the generations that would put the old login hash back (`nixos-rebuild list-generations`, then `sudo nix-env -p /nix/var/nix/profiles/system --delete-generations <numbers>` and `nh os boot` to rewrite the boot menu). Keep at least one older generation from after Phase G's login step.
6. `rm -f "$d"/* && rmdir "$d"`.
7. Docs (Claude): check that `AGENTS.md`, `secrets/README.md` and `README.md` describe the final state, and tick item 1 in `TODO.md`.

**Gate:** `INSTALL TEST PASSED`, all three USB checks `ok`, and `nix flake check -v` passes.
