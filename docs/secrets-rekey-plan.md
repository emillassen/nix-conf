# Secrets re-key: runbook for TODO item 1

This is the step-by-step for Phase 1 of [`yubikey-plan.md`](yubikey-plan.md), which has the reasoning behind it. Today the single age key at `~/.config/sops/age/keys.txt` is readable by every process emil runs, it is the only recipient of every secret (`luks.yaml` included), and every old ciphertext of those files is public. When this runbook is done, a root-only machine key decrypts at boot, an offline backup key is the recovery path, both are post-quantum, and each credential the old key could reveal has been replaced, so what it opens in git history no longer works anywhere.

Each phase ends with a gate. Do not start the next phase until the gate passes. Every gate is built to fail when its step failed: a decrypt test uses exactly one identity, a password test checks the typed password against the hash itself rather than through PAM (fingerprint login is `sufficient` in both `login` and `sudo`, and SDDM logs in automatically), and nothing counts as passed on an exit status alone where a wrong result can also exit 0.

Reviewed by Codex (gpt-6.3-astra, high effort) on 2026-12-20; its five blockers and six should-fix findings are folded in.

## Checked against the pinned versions (2026-12-20)

| Claim the plan rests on                                                               | Checked how                                                                                                      |
| ------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------- |
| `age-keygen` makes post-quantum (`age1pq1…`) keys by default, `-o` writes 0600        | age 1.4.0, `cmd/age-keygen/keygen.go`                                                                            |
| The sops CLI encrypts to and decrypts with them                                       | sops 3.13.3, `age/keysource.go`: `age1pq1` recipients, `AGE-SECRET-KEY-PQ-1` identities                          |
| sops-nix decrypts with them at activation                                             | sops-nix `c60841d`: `sops-install-secrets` builds against sops 3.13.3 and age 1.3.1                              |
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

Every phase below runs in a bash shell from the dev shell (`nix develop -c bash`, not zsh), with these pasted in first. They make a decrypt test use exactly one identity: no home directory, no XDG config, no SSH keys, no key command unless it is the one being tested.

```bash
set -o pipefail
SOPS="$(command -v sops)"; YQ="$(nix build --no-link --print-out-paths nixpkgs#yq-go)/bin/yq"
d="${d:-$(mktemp -d /tmp/rekey.XXXXXX)}"   # /tmp is tmpfs; mktemp makes it 0700
echo "scratch: $d"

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
recips() { "$YQ" -o=json '.sops' "$1" | jq -c '{age: ([.age[]?.recipient] | sort), other: ([.pgp, .kms, .gcp_kms, .azure_kv, .hc_vault, .key_groups] | map(select(. != null and . != [])) | length)}'; }
want()   { jq -cn '{age: ($ARGS.positional | sort), other: 0}' --args "$@"; }
pubkey() { "$YQ" ".keys[] | select(anchor == \"$1\")" .sops.yaml; }   # a public key from .sops.yaml

# The one post-quantum recipient an identity file yields, or failure.
pq_of() { local r; r="$(age-keygen -y "$1")" || return 1; [[ "$r" =~ ^age1pq1[0-9a-z]+$ ]] || return 1; printf '%s\n' "$r"; }

# Typed password against a hash, without PAM and without echo: the hash sops
# would install (pwcheck sops) or the one in force now (pwcheck shadow), read
# as root and never copied anywhere. Prints MATCH or NO MATCH.
pwcheck() {
  sudo perl -e '
    my $h;
    if ($ARGV[0] eq "shadow") { open my $f, "<", "/etc/shadow" or die; while (<$f>) { $h = (split /:/)[1] if /^emil:/ } }
    else { open my $f, "<", "/run/secrets-for-users/emil_password_hash" or die; chomp($h = <$f>) }
    $h //= "";
    open my $t, "+<", "/dev/tty" or die; print $t "password: "; system "stty -echo </dev/tty";
    chomp(my $p = <$t>); system "stty echo </dev/tty"; print $t "\n";
    print(((crypt($p, $h) // "") eq $h && length $h > 3) ? "MATCH\n" : "NO MATCH\n")' "$1"
}
```

## Phase A: inventory (changes nothing)

```bash
# Every account, group and membership that exists now, against the
# users-groups.json the activation applies (extraGroups already merged in).
# Phase F makes that file the only source, so whatever only exists here
# disappears then. Checked 2026-12-20: both print nothing.
J="$(grep -o '/nix/store/[^ ]*users-groups.json' /run/current-system/activate | head -n1)"
comm -23 <(getent passwd | cut -d: -f1 | sort) <(jq -r '.users[].name' "$J" | sort)
diff <(jq -r '.groups[] | "\(.name):\(.members | sort | join(","))"' "$J" | sort) \
  <(getent group | awk -F: '{n = split($4, m, ","); asort(m); s = ""; for (i = 1; i <= n; i++) s = s (i > 1 ? "," : "") m[i]; print $1 ":" s}' | sort)

# The LUKS volume: which device, which keyslots and tokens are in use.
dev="$(sudo cryptsetup status crypted | awk '/device:/ {print $2}')"; echo "$dev"
sudo cryptsetup luksDump "$dev" | sed -n '/^Keyslots:/,$p'

# The current key really is the one in Bitwarden.
export BW_SESSION="$(bw unlock --raw)"
[ "$(bw get notes fw13-age-key | age-keygen -y)" = "$(pubkey emil)" ] && echo "bitwarden key = .sops.yaml key"
[ "$(age-keygen -y ~/.config/sops/age/keys.txt)" = "$(pubkey emil)" ] && echo "local key = .sops.yaml key"
```

Also: have the installer USB to hand, and the offline encrypted USB. Write down whether a LUKS header backup (`cryptsetup luksHeaderBackup`) or a disk image of this laptop exists anywhere. Either one still opens with the old passphrase after Phase G, so it has to be found now.

**Gate:** both comparisons print nothing, or every line they print is declared in the config before Phase F. Exactly one passphrase keyslot and no tokens, or you know what each extra one is. Both keys match.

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

Copy `$d/backup.txt` onto the offline encrypted USB. Keep `$d/backup.txt` itself until Phase E is done (it is in tmpfs, so a reboot loses it; Phase C says how to get it back).

**Gate:**

```bash
[ "$(bw get notes fw13-age-machine | pq_of /dev/stdin)" = "$MACHINE" ] && echo "bitwarden machine ok"
[ "$(bw get notes fw13-age-backup | pq_of /dev/stdin)" = "$BACKUP" ] && echo "bitwarden backup ok"
[ "$(pq_of /path/on/the/usb/backup.txt)" = "$BACKUP" ] && echo "usb backup ok"
bw lock
```

All three lines must print. An empty answer from a failed read cannot pass, since `pq_of` refuses anything that is not one `age1pq1` recipient.

## Phase C: the new keys beside the old one, and boot on the machine key

Code changes (Claude makes them, in one commit):

- `.sops.yaml`: keys `&machine` and `&backup` (the two values above) next to `&emil`. `smb.yaml` and `system.yaml` go to `emil, machine, backup`; `luks.yaml` goes to `emil, backup`.
- `nixos/common/sops.nix`: `keyFile = "/var/lib/sops-nix/key.txt";` and `sshKeyPaths = [ ];` stated explicitly.
- `scripts/pre-install-secrets.sh`, in the same commit, because from now on the old install path writes the key to the wrong place: `fetch` reads `fw13-age-backup` and `fw13-age-machine`, checks each is a `.sops.yaml` recipient, decrypts `luks.yaml` with the backup key alone and proves the machine key alone opens `system.yaml` and `smb.yaml` (all through an isolated environment like the helpers'), and stages only the machine key and the LUKS passphrase; `install` writes the machine key to `/mnt/var/lib/sops-nix/key.txt` (root, 0700 directory, 0600 file).

Re-encrypt, with the old key alone:

```bash
with_file ~/.config/sops/age/keys.txt updatekeys -y secrets/smb.yaml secrets/system.yaml secrets/luks.yaml
MACHINE="$(pubkey machine)" BACKUP="$(pubkey backup)" EMIL="$(pubkey emil)"
for f in smb system; do [ "$(recips secrets/$f.yaml)" = "$(want "$EMIL" "$MACHINE" "$BACKUP")" ] && echo "recipients ok $f"; done
[ "$(recips secrets/luks.yaml)" = "$(want "$EMIL" "$BACKUP")" ] && echo "recipients ok luks"
for f in smb system; do check yes secrets/$f.yaml as_root /var/lib/sops-nix/key.txt; done
check no secrets/luks.yaml as_root /var/lib/sops-nix/key.txt
for f in smb system luks; do check yes secrets/$f.yaml with_file "$d/backup.txt"; done
```

Test the install script against a throwaway target, both halves:

```bash
sudo mount -t tmpfs -o size=16m,mode=755 tmpfs /mnt
./scripts/pre-install-secrets.sh fetch && sudo ./scripts/pre-install-secrets.sh install
sudo stat -c '%a %U:%G %n' /mnt/var/lib/sops-nix /mnt/var/lib/sops-nix/key.txt   # 700 root:root, 600 root:root
sudo cmp /mnt/var/lib/sops-nix/key.txt /var/lib/sops-nix/key.txt && echo "installed key = machine key"
ls /tmp/fw13-age-* /tmp/secret.key 2>/dev/null; echo "(nothing listed above: staged files removed)"
sudo umount /mnt
```

Then `nix flake check -v`, commit, and:

```bash
nh os boot      # not switch: the running generation stays as the fallback
systemctl reboot
```

**Gate (after the reboot):**

```bash
systemctl show sops-secrets-validation -p Result -p ExecMainStatus   # Result=success, ExecMainStatus=0
journalctl -b -g 'sops-install-secrets|password file|failed to decrypt' --no-pager   # nothing alarming
sudo umount /mnt/<a share> 2>/dev/null; ls /mnt/<a share> >/dev/null && findmnt -t cifs /mnt/<a share>   # a fresh mount, so a fresh login to the NAS
```

`$d` was in tmpfs, so after the reboot run the helpers again and get the backup key back into a fresh `$d`: `export BW_SESSION="$(bw unlock --raw)"; (umask 077; bw get notes fw13-age-backup > "$d/backup.txt"); bw lock`.

**Rollback:** the previous generation in the boot menu. The old key is still in place and still a recipient.

## Phase D: show the old key is no longer needed

Move it out of the home directory, to a root-only place, rather than renaming it beside itself (which would leave it readable):

```bash
sudo install -d -m 700 -o root -g root /root/sops-old
sudo mv ~/.config/sops/age/keys.txt /root/sops-old/keys.txt
systemctl reboot
```

**Gate:** after the reboot, the same three checks as Phase C. A reboot, not a switch: `/run/secrets` starts empty then, so the validator cannot pass on files a previous activation left behind.

A generation from before Phase C looks for the key in the old place. To boot one, first `sudo install -m 600 -o emil -g users /root/sops-old/keys.txt ~/.config/sops/age/keys.txt` (the directory may need making again).

## Phase E: drop the old key and rotate the data keys

From here on, the old key no longer opens anything new. Code changes:

- `.sops.yaml`: remove `&emil` everywhere.
- `flake.nix` dev shell: `SOPS_AGE_KEY_CMD = "sudo cat /var/lib/sops-nix/key.txt";` (decision 2), and `yq-go` in its packages.

First, a positive control: the old key, alone, still opens a file from before this phase. Otherwise the "old key opens nothing" test at the end proves nothing.

```bash
check yes secrets/smb.yaml as_root /root/sops-old/keys.txt
```

Then all of it in one fail-fast run, so a failure halfway cannot leave a file looking done:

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
    [ -z "$(comm -12 "$d/$f.before" "$d/$f.after")" ] || { echo "rotate left old ciphertext in $f"; exit 1; }
  done
  echo "all three rotated"
)
```

**Gate:**

```bash
MACHINE="$(pubkey machine)" BACKUP="$(pubkey backup)"
for f in smb system; do [ "$(recips secrets/$f.yaml)" = "$(want "$MACHINE" "$BACKUP")" ] && echo "recipients ok $f"; done
[ "$(recips secrets/luks.yaml)" = "$(want "$BACKUP")" ] && echo "recipients ok luks"
for f in smb system; do check yes secrets/$f.yaml as_root /var/lib/sops-nix/key.txt; done
check no  secrets/luks.yaml as_root /var/lib/sops-nix/key.txt
for f in smb system luks; do check yes secrets/$f.yaml with_file "$d/backup.txt"; done
for f in smb system luks; do check no  secrets/$f.yaml as_root /root/sops-old/keys.txt; done
```

Then `nix flake check -v`, commit, `nh os boot`, reboot, and the Phase C gate.

## Phase F: `users.mutableUsers = false`

The reasoning is in `yubikey-plan.md` (Phase 1, after the table). This is the phase that can lock emil out, and the boot menu does not reliably undo it: a generation from before still has `mutableUsers = true`, which keeps whatever `/etc/shadow` holds, including a `!` written by a failed activation.

Before changing anything:

```bash
# The hash sops would install must be the password you type. (If it is not, the
# sops value is stale: fix that first, with Phase G's login step.)
pwcheck sops      # MATCH
pwcheck shadow   # MATCH
```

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

**If emil is locked out anyway:** boot the installer USB, `cryptsetup open <device> crypted`, `mount /dev/mapper/crypted /mnt`, `mount <ESP> /mnt/boot`, `nixos-enter --root /mnt`. Inside it, check `/var/lib/sops-nix/key.txt` (put the machine key back from Bitwarden or the USB if it is missing), then `passwd emil` so there is a working password at once. The next activation rewrites it from sops, which is correct once the key is in place.

## Phase G: change the secret values

This is what ends the exposure. Each credential the old key can read in history gets replaced, and each one is checked where it is used. Do them in this order.

**Login password.** A new password, not used anywhere else. With the root shell open:

```bash
mkpasswd -m yescrypt        # type the new password; prints its hash
with_machine edit secrets/system.yaml    # replace emil_password_hash with that hash
nh os switch
pwcheck shadow   # MATCH with the new password
```

Then a TTY login and the lock screen with the new password typed. Commit. Note: booting a generation from Phase F up to now reinstalls the old hash, since with `mutableUsers = false` every generation carries its own. That is a way back, and also a reason the old password must not be reused.

**SMB password.** Change it on the NAS first, then:

```bash
with_machine edit secrets/smb.yaml     # smb_password; the username stays
nh os switch
sudo umount /mnt/<a share>; ls /mnt/<a share> >/dev/null; findmnt -t cifs /mnt/<a share>   # remounted, so authenticated with the new password
```

Close anything using the share before the `umount`. Commit. The username does not change; it was never the secret part.

**LUKS passphrase.** Last, because it touches boot. A new slot is added beside the working one, checked, booted, and only then is the old one removed:

```bash
dev="$(sudo cryptsetup status crypted | awk '/device:/ {print $2}')"
sudo cryptsetup luksDump "$dev" | sed -n '/^Keyslots:/,$p'   # must match Phase A; stop if not
sudo cryptsetup luksAddKey "$dev"          # asks for the current passphrase, then the new one twice
sudo cryptsetup luksDump "$dev" | sed -n '/^Keyslots:/,$p'   # note the new slot's number: NEW, the old one: OLD
with_file "$d/backup.txt" edit secrets/luks.yaml             # luks_key = the new passphrase
# The exact bytes the installer will hand to cryptsetup must open the new slot:
with_file "$d/backup.txt" decrypt --extract '["luks_key"]' secrets/luks.yaml |
  sudo cryptsetup open --test-passphrase --key-slot NEW --key-file=- "$dev" && echo "luks.yaml opens slot NEW"
```

Commit, push (so the encrypted record of the new passphrase is off this machine), then a cold boot typing the new passphrase. Only after that:

```bash
sudo cryptsetup luksKillSlot "$dev" OLD    # asks for a passphrase that stays
sudo cryptsetup open --test-passphrase "$dev"   # type the OLD passphrase: must fail
```

If a header backup or disk image turned up in Phase A, destroy it now, or it still opens with the old passphrase.

## Phase H: clean up

- Shred the old key: `sudo shred -u /root/sops-old/keys.txt && sudo rmdir /root/sops-old`, and `rmdir ~/.config/sops/age ~/.config/sops` if they are empty. Generations from before Phase C can no longer decrypt after this.
- Delete the Bitwarden item `fw13-age-key`, and `rm -r "$d"`.
- Re-run the install-script test from Phase C against the final files, before relying on it.
- Docs (Claude): `AGENTS.md` Secrets section, `secrets/README.md`, `README.md`, and tick item 1 in `TODO.md`.

**Gate:** the Phase C install-script test passes again; `nix flake check -v` passes.
