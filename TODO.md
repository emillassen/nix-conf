# TODO

## YubiKey setup

Move SSH, logins, sudo and disk unlock to FIDO2 on two YubiKeys, keep OpenPGP for commit signing, and take the sops key out of the home directory. The reasoning, the Nix snippets and the hardware tests are in [`docs/yubikey-plan.md`](docs/yubikey-plan.md); each phase has a gate there to pass before starting the next. The sops and LUKS phases are planned at high effort and reviewed before switching (see Model routing in `AGENTS.md`).

- [x] **0. Inventory.** Done 2026-12-10. Both keys are YubiKey 5C NFC on firmware 5.4.3 with the same three subkeys, and they are kept (see the plan). The offline backup opens and its passphrase works, but it holds only the master key and the stray encryption subkey `51A784B007FBE987`: it was exported before the three card subkeys were made, so their secrets exist only on the two YubiKeys.
- [ ] **1. Secrets.** Add a root-only machine age key (`/var/lib/sops-nix/key.txt`) and an offline backup age key, re-encrypt, switch `sops.age.keyFile`, reboot, drop the old key, run `sops rotate`, then rotate the SMB password, the login password and the LUKS passphrase. Update `scripts/pre-install-secrets.sh`.
- [ ] **2. Accounts.** GitHub passkeys and Bitwarden FIDO2 two-step login on both keys; recovery codes on paper; start the list of which key is enrolled where.
- [ ] **3a. SSH, side by side.** One resident `ed25519-sk` key per YubiKey, public keys to GitHub, the LAN hosts and the MiSTer; `programs.ssh.settings` with `IdentitiesOnly`, gpg-agent SSH still on as a fallback. Home Manager then owns `~/.ssh/config`, which today is a hand-written file holding the `ansible-homelab` block `Host ansible-controller` (`192.168.1.103`, user `ansible`, `IdentitiesOnly yes`, `StrictHostKeyChecking yes`; that repo's README, "Laptop: SSH to the controller"): move it into `programs.ssh` first, or it is gone. In ansible-homelab, add both sk keys next to `emil_ssh_key` (`inventory/group_vars/all/main.yml`; the base role and the controller's `authorized_keys.j2` take a single key today, so they need a list) and apply every guest before 3b.
- [ ] **3b. SSH, cutover.** `programs.gnupg.agent.enableSSHSupport = false`; remove the OpenPGP auth key from GitHub and the hosts. In ansible-homelab that is dropping the old `emil_ssh_key` and running `run apply` on every guest, with a fresh login through an sk key tested first.
- [ ] **4. Git.** Set `programs.git.signing.format = "openpgp"` explicitly; `ykman openpgp keys set-touch sig cached` on both keys.
- [ ] **5. PAM.** pam_u2f per service (sudo, polkit-1, kde), never globally and never on `login`; keep a root shell open while switching.
- [ ] **6. LUKS.** `systemd-cryptenroll --fido2-device=auto` for each key, keep the passphrase slot; `fido2-device=auto` and `token-timeout=10s` in `crypttabExtraOpts` (`boot.loader.systemd-boot.editor = false` is already set, independently of this phase). Cold-boot with key A, key B and no key.
- [ ] **7. Steady state.** Bring key B up to date quarterly; before the subkeys expire on 2027-06-29, renew or move signing to SSH (import the current public key onto the backup first, since the backup's signatures predate the last expiry change, and let `51A784B007FBE987` lapse instead of extending it); add YubiKey age recipients once age-plugin-yubikey 0.6 is in nixpkgs and tested.

## Leftovers on the laptop

Removing an app from the config removes its package, not what it left in `$HOME` or `/var`. Do this at home, after the next `nh os switch`. Check for credentials first: some of these hold tokens that are still valid on the server even after the files are deleted.

- [x] **Credentials, revoked.** Done 2026-12-11: GitHub Copilot's OAuth token and the Immich CLI's API key, and their files.
- [x] **GNOME keyring.** Deleted 2026-12-11 (unused: Chromium and Remmina keep their secrets in KWallet), after revoking the old Nextcloud app passwords it held in plaintext. The NAS password in it is rotated in YubiKey phase 1.
- [x] **Removed apps.** Deleted 2026-12-11: everything listed before, in `$HOME` and under `/etc` and `/var`, plus GNOME-era and uninstalled apps' data found by a scan.
- [x] **Scan for the rest.** Done 2026-12-11. Kept on purpose: `~/.local/share/fheroes2` (game data copied in by hand, see `games.nix`) and `~/.config/BambuStudio` (printer setup), both for apps that are only commented out.
