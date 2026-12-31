# AGENTS.md

This file provides guidance to coding agents (Claude Code, Codex) when working with code in this repository.

## What This Is

A NixOS flake configuration for a Framework 13 7040 AMD laptop (host `fw13`, 64GB RAM, Radeon 780M iGPU), running KDE Plasma 6 on Wayland. Single host, single user (`emil`, zsh, home at `/home/emil`). Home Manager is integrated as a NixOS module, shares the system nixpkgs instance (`home-manager.useGlobalPkgs = true`), and installs `home.packages` through the system closure at `/etc/profiles/per-user/emil` (`useUserPackages = true` — not the mutable `~/.nix-profile`, whose GC root `nh clean` 4.4.0 deletes, nh issue #722). `README.md` has a feature overview. Open work is listed in `TODO.md`, with longer plans behind its entries in `docs/`.

## Build and Development Commands

```bash
# Rebuild and switch (nh is enabled; NH_FLAKE is set system-wide via programs.nh.flake)
nh os switch

# The standard way
sudo nixos-rebuild switch --flake /home/emil/Documents/nix-conf#fw13

# Format all Nix files. The formatter is nixfmt-tree (treefmt+nixfmt), which walks
# the tree itself — plain nixfmt breaks under `nix fmt` on Nix >= 2.25.
nix fmt

# Main validation gate: pre-commit hooks + full evaluation of the fw13 system.
# CI is disabled (see below), so always run this locally before committing.
nix flake check -v

# Update flake inputs
nix flake update

# Update them without breaking the build: search for the newest lock that still
# builds fw13, per input, and write that (zsh abbr `fus`). -n reports what has
# updates without building anything.
./scripts/flake-up-safe.sh

# Dev shell: sops, age, pre-commit tooling (also installs the git hooks)
nix develop

# Edit encrypted secrets (smb.yaml, system.yaml, luks.yaml)
sops secrets/smb.yaml

# Store/generation cleanup is automated (programs.nh.clean: --keep-since 30d --keep 10);
# manual equivalent (a bare `nh clean all` keeps a single generation):
nh clean all --keep-since 30d --keep 10

# Custom packages can be built directly
nix build .#devilutionx

# Bump filebot to the latest upstream release (nixpkgs lags it by months).
./pkgs/filebot/update.sh       # -n reports what would change, writes nothing

# The shell test suite: hermetic, offline, no network and no Nix daemon.
# Takes ~2 minutes. Not wired into `nix flake check` - run it by hand.
./tests/run.sh                 # everything
./tests/run.sh flake-up-safe   # only cases whose path matches
KEEP_TMP=1 ./tests/run.sh drtv-dl/04   # leave the case's temp dir behind

# The other half of that: build the pkgs/ script derivations for real (which is
# where shellcheck, and flake8 for misterzine-jellyfin-update, runs for them)
# and run each one's -h.
./tests/build-check.sh
```

Zsh abbreviations on the host: `ns`/`nsu` (rebuild/upgrade), `nix-clean`, `fu` (plain `nix flake update`), `fus`.

`scripts/flake-up-safe.sh` keeps the lock as new as it can be while `fw13` still builds: it tries every input at its tip, splits a failing set in half, then bisects each input left behind (a channel's releases for a nixpkgs input, one candidate per day otherwise) and pins the newest revision that builds. The design, flags and the reasons behind them are in [`docs/flake-up-safe.md`](docs/flake-up-safe.md); read it before changing the script.

## Architecture

**flake.nix** is the entry point. Outputs: `nixosConfigurations.fw13`, `packages` (from `pkgs/`), `formatter` (nixfmt-tree), `overlays`, `devShells`, `checks` (pre-commit), plus empty `nixosModules`/`homeModules` stubs (`modules/` is placeholder; `homeModules` is the standard output name, not `homeManagerModules`). `systems` is Linux-only (x86_64 + aarch64).

Inputs: nixpkgs (nixos-unstable), nixpkgs-stable (26.11), disko, home-manager, nixos-hardware, nix-vscode-extensions, sops-nix, pre-commit-hooks (URL is `cachix/git-hooks.nix`, the renamed pre-commit-hooks.nix repo), nixvim, catppuccin, nixos-channelstatus (the Plasma panel widget showing how long ago each NixOS channel advanced, installed through `home.packages`; it replaced a hand-installed copy under `~/.local/share/plasma/plasmoids`, which would shadow it if it came back), llm-agents. Every input follows the main nixpkgs **except `llm-agents`**, which keeps its own pinned nixpkgs on purpose so the numtide binary cache applies — do not add `follows` to it.

- `nixos/configuration.nix` — Main system config. Imports hardware config, disks, KDE, and the `common/` modules, and wires in Home Manager. All nixpkgs overlays and config (allowUnfree) live **here** and serve both system and HM: `additions` (pkgs/), `modifications` (currently just `filebot`, whose whole expression lives in `pkgs/filebot/` — see below), `stable-packages` (`pkgs.stable`), `nix-vscode-extensions` (`pkgs.vscode-marketplace.*`). The AI agents are deliberately not an overlay: they are referenced directly as `inputs.llm-agents.packages.<system>.*` (in `home.nix` and `config/vscode.nix`), the pattern upstream's README documents, so the numtide cache applies.
- `nixos/common/` — `pipewire.nix` (audio), `sops.nix` (secrets, see below), `yubikey.nix` (GPG agent + SSH support, yubikey-manager, touch detector), `cifs.nix` (NAS automounts at `/mnt/<share>` from 192.168.1.30, credentials via a sops template), `steam.nix` (+ gamemode, proton-ge), `catppuccin.nix` (system theming: TTY, Plymouth).
- `nixos/kde.nix` — active desktop (Plasma 6, Plasma Login Manager, autologin). The login screen has no themes; it uses a copy of emil's Plasma settings, made by hand in System Settings (README).
- `nixos/disks.nix` — Disko layout: GPT, 2G ESP, LUKS (`crypted`, discards allowed) with ext4 root. `passwordFile = /tmp/secret.key` is only used at install time.
- System notables: systemd initrd + Plymouth (themed LUKS prompt, `password-echo=no`), latest kernel, zram swap, tmpfs `/tmp` (16G), systemd-boot capped at 10 generations with its boot-time editor off (`editor = false`; the default lets anyone at the keyboard pass `init=/bin/sh`), fwupd (stable LVFS remote only), fprintd, Proton VPN (a user package), fw-fanctrl, rtl-sdr, Danish locale and `dk`/`nodeadkeys` layout. `systemd.services.NetworkManager.stopIfChanged = false`: a switch otherwise stops a changed NetworkManager before activating, and on 2026-11-09 a lock update that also re-executed systemd did so while a NAS share was mounted — the generator run stalled 90s on the unreachable share and PID 1 froze ("Freezing execution"), leaving no network until a hard reboot. Restarted after the re-exec instead, the network stays up through it. Flake-only Nix: `nix.channel.enable = false` (NIX_PATH/registry resolve to the flake's nixpkgs via `nixpkgs.flake.*` defaults) and scheduled `nix.optimise` instead of `auto-optimise-store`. `system.stateVersion = "26.05"` — do not bump it.

**home-manager/home.nix** is the HM entry point for `emil`. Per-app configs in `home-manager/config/`: git (+ delta, gh, GPG signing), catppuccin, ghostty, nixvim, zsh (+ starship, zsh-abbr), vscode, helix, games, misterzine (installs `misterzine-jellyfin-update` and sets the MiSTer's address; there is deliberately no timer, see below), kde (keys in files Plasma also writes, set one by one with `kwriteconfig6` from an activation step rather than owning the file — so far `kded5rc`, which kded6 still reads, turning off `trashdirnotify`: it watches the `.Trash-1000` KIO makes on every NAS share a file was deleted from, and its existence check on a share that idled out of its automount mounted it again, so each such share remounted every minute). The Nextcloud desktop client is a plain package that autostarts through its own setting (`~/.config/autostart`), not a home-manager service.

**pkgs/** — custom packages, exposed via the `additions` overlay and the `packages` output:

- `drtv-dl` — yt-dlp wrapper that downloads DRTV series, seasons and films with Jellyfin naming, writes Jellyfin sidecars (NFO, posters) and checks every download before keeping it. Carries three yt-dlp patches (`fix-drtv-new-api.patch`, `fix-drtv-season-metadata.patch`, `fix-drtv-jpeg-images.patch`). Behaviour, flags and the reasons behind them: [`pkgs/drtv-dl/README.md`](pkgs/drtv-dl/README.md); read it before changing the script.
- `standardebooks-dl` — pure-shell (curl + unzip) sync of a Calibre-style library with the free ebooks at standardebooks.org, paced by a quota ledger that mirrors the site's download limit. Behaviour, layout and the measured rate limit: [`pkgs/standardebooks-dl/README.md`](pkgs/standardebooks-dl/README.md); read it before changing the script.

  **Hazard:** a hidden `/honeypot` link in the site header is wired to fail2ban with `bantime = 24h, maxretry = 1` — a single GET firewall-bans the IP for 24 hours. Never follow SE links blindly; only construct download/catalog URLs.

- `misterzine-jellyfin-update` — Python (`writers.writePython3Bin`, flake8 at build time) that builds MisterZine Jellyfin, a Jellyfin client for MiSTer FPGA, from the newest public upstream release and installs it on the MiSTer at 192.168.1.80 over SSH. Run by hand: an hourly timer was removed because it ran upstream's build scripts unattended. Details: [`pkgs/misterzine-jellyfin-update/README.md`](pkgs/misterzine-jellyfin-update/README.md).
- `vuescan` — unfree scanner binary fetched from a personal mirror (github.com/emillassen/binary-mirror releases), autoPatchelf'd; the release tag/URL interpolates `version`. x86_64 only: the `packages` output filters every system's set by `meta.platforms` (`lib.meta.availableOn`), so aarch64-linux does not export it. Its udev rules (`MODE="0666"` per supported scanner, as the vendor ships them) are registered in `nixos/configuration.nix` with `services.udev.packages`, since the package itself is installed through `home.packages`, where rules reach no udev.
- `filebot` — nixpkgs' filebot with `version`/`src` repinned to the latest release on get.filebot.net, because nixpkgs lags by months (5.2.1 there against 5.3.1 upstream; NixOS/nixpkgs#533518 for 5.2.3 open since June); the rest of the derivation stays nixpkgs'. Also adds the `.desktop` file and icons upstream omits, extracted from `filebot.jar` — which has junk before the zip header, so `unzip` always exits 1 and the extracted file is tested instead of the status. Refresh with `pkgs/filebot/update.sh`: it reads the version off the portable-tarball link on filebot.net (there is no git repo, release feed or API) and refuses anything older than the pin, so a cached page can't downgrade the system. Deliberately **not** in `pkgs/default.nix` — it is applied by the `modifications` overlay and exposed separately in `flake.nix`, since an overlay that both defines and consumes `filebot` is infinite recursion; `nix build .#filebot` tests a bump.
- `devilutionx` — built from a pinned upstream master commit with vendored dependency pins (`FETCHCONTENT_SOURCE_DIR_*`); refresh with `pkgs/devilutionx/update.sh`.

## Tests

`tests/` holds a hermetic bash suite for the three big shell scripts
(`flake-up-safe.sh`, `standardebooks-dl.sh`, `drtv-dl.sh`), plus the history-cleanup
skill's `clean-history.py`, which rewrites the real shell history and so earns cases of its
own (`tests/cases/history-cleanup/`, real zsh with `HOME`/`ZDOTDIR` pointed at an empty
scratch directory). It is **deliberately not part of `nix flake check`**: it needs no Nix
daemon and no network, and keeping it out means `nix flake check` stays what it was. Run it
with `./tests/run.sh`; it exits non-zero if any case fails, and a full run is about two
minutes.

- `tests/run.sh` — the runner. Arguments are substring filters on the case path. Each case
  runs under a deadline (`CASE_TIMEOUT`, default 120 s), so a locking regression that hangs
  shows up as a failed case instead of a run that never ends.
- `tests/lib/` — `assert.sh` (assertions that report case, expectation and actual, and keep
  going), `harness.sh` (temp dirs, PATH assembly, preamble synthesis, `extract_funcs`),
  `sim-flake.sh` / `se.sh` / `drtv.sh` (per-target scenario builders), `mkepub.py`.
- `tests/stubs/` — programmable fakes for `nix`, `git`, `curl`, `gh`, `yt-dlp`, `ffprobe`,
  `ffmpeg`, `systemd-inhibit`, `date` and `sleep`. Most read a scenario file and log their
  own invocations, which is what makes "how many builds did that cost" and "was this
  episode extracted at all" assertable; `date` only reads the fake clock, and `sleep` logs
  and advances it.
- `tests/cases/<script>/NN-name.sh` — one case per file.

Every case works in a fresh temp directory and points `TMPDIR` inside it, so the scratch
directories the scripts make for themselves go too — `flake-up-safe.sh` deliberately
_keeps_ its working directory whenever a run fails or holds an input back, which most of
its cases do on purpose, and a full run would otherwise leave a few hundred of them in
`/tmp`.

Two things about the design are load-bearing. **The two `pkgs/` fragments have no shebang
and no `set` line**: `writeShellApplication` supplies `set -o errexit/nounset/pipefail`, so
running one with plain `bash file.sh` drops all three and hides exactly the class of bug
worth hunting. The harness synthesizes that preamble itself
(`tests/cases/harness/00-preamble.sh` guards the assumption). And **runtimeInputs are
_prepended_ to PATH**, so a stub can never shadow the real `yt-dlp` or `curl` inside a
built derivation — which is why the suite runs the raw fragment under its own preamble with
PATH pointing at the stub directory, and leaves the real-derivation check to
`tests/build-check.sh`.

Nothing in the suite touches the network. For standardebooks.org that is not merely tidy: a
hidden `/honeypot` link in their page header is wired to fail2ban with `maxretry = 1,
bantime = 24h`.

Extending the suite is what the `/test-scripts` skill
(`.agents/skills/test-scripts/`) is for: its `references/` carry the stub contracts, the
findings ledger (fixed, refuted, still uncovered) and the bash traps that have already
cost a debugging round.

## Secrets (sops-nix + age)

- `.sops.yaml` — single age recipient and per-file creation rules. The age key lives at `~/.config/sops/age/keys.txt` (`generateKey = false`; fetched from Bitwarden at install time by `scripts/pre-install-secrets.sh`; `scripts/setup-yubikey.sh` provisions YubiKey material — both need the `bw` CLI, and both take a session with `bw login/unlock --raw`, since a login alone leaves the vault locked). The install script has two phases because they straddle disko: `fetch` (before disko: stages the key in `/tmp`, checks it is an age key and a `.sops.yaml` recipient, and decrypts `luks.yaml` with `sops decrypt --extract` to `/tmp/secret.key`) and `install` (after disko mounts `/mnt`, before `nixos-install`, whose activation already needs the key for `emil_password_hash`: copies it to `/mnt/home/emil/.config/sops/age/keys.txt` owned by uid 1000 — pinned as `users.users.emil.uid` for exactly this — and deletes both staged files). It refuses to run `install` while `/mnt` is not a mount point. `setup-yubikey.sh` reads the fingerprint from the `pub.asc` it fetches and writes `~/.ssh/emillassen.pub` from `gpg --export-ssh-key`, replacing the file only with a key that came out.
- `smb.yaml` → `smb_username`/`smb_password`, decrypted to `/run/secrets/`, consumed through a sops template as CIFS credentials.
- `system.yaml` → `emil_password_hash` (`neededForUsers = true`), decrypted to `/run/secrets-for-users/`.
- `luks.yaml` → LUKS key, **intentionally not declared** in `sops.nix`: it is only used at install time by disko, so it never lands on the running system.
- A `sops-secrets-validation` oneshot service checks at boot that secrets are readable; paths are derived from `config.sops.secrets.<name>.path` (the location differs for `neededForUsers` secrets). It has no dependency on sops-nix itself: there is no `sops-nix.service` (secrets are installed by an activation script, or by `sops-install-secrets.service` before `sysinit.target` with `useSystemdActivation`), and requiring that nonexistent unit kept the validator from ever running.
- The `sops-encrypted` pre-commit hook parses each file pre-commit hands it (`secrets/**.yaml`) with yq and fails unless there is `sops` metadata with an encrypted `mac` and every value outside it (`false` and `null` included, which jq's `paths(scalars)` skipped) is a complete `ENC[AES256_GCM,data:…,iv:…,tag:…,type:…]` string — the old `grep -q "sops:"` passed plaintext that kept its metadata block, or a comment mentioning `sops:`. More detail in `secrets/README.md`.

## CI/CD — present but intentionally disabled

One workflow exists in `.github/workflows/`, and it is **manually disabled** — the owner doesn't use it currently. Do not assume CI validates anything, and do not re-enable it unless asked; local `nix flake check` is the gate. What `ci.yml` would run is in `README.md`.

Updates are run locally: `scripts/flake-up-safe.sh` for the lock, `pkgs/devilutionx/update.sh` and `pkgs/filebot/update.sh` for the pinned packages. The weekly workflows that used to open update PRs for the first two were removed on 2026-11-10, with their stale bot branches.

The action versions live in the workflow file itself, pinned by tag, not by commit SHA. Nothing bumps them: the repo has no Renovate config and no Dependency Dashboard. The Renovate app did open action-bump PRs until 2026-09-10 (all merged or closed), and none since. Update them by hand if the workflow is ever turned back on; do not add a Renovate config.

## Key Patterns & Gotchas

- **This repo is public: keep personal data out of it.** Nothing about the household, what is in the media libraries, reading or listening, mail or accounts goes into the code, the docs, the tests or commit messages; use made-up names in examples and fixtures. Tools such as drtv-dl belong here, the data they work on does not. Skills used in every repo live in the homelab repo's `user-skills/` (`link-skills.sh` links them into `~/.claude/skills` and `~/.agents/skills`); private ones live outside any repo (in Nextcloud), symlinked by hand.
- **emil is not a Nix trusted user, `accept-flake-config` is off, and the flake has no `nixConfig` — keep it that way.** A trusted user can hand the root daemon a `post-build-hook` or a program-running substituter, so it is root without sudo; with `accept-flake-config` on, any flake emil runs gets the same through its `nixConfig` (NixOS/nix#9649, still open). The binary caches are in `nix.settings`, and `nixos-install` gets them with `--option` (README).
- **Never set `nixpkgs.*` options (overlays/config) inside Home Manager modules** — with `useGlobalPkgs` that is a hard eval error. Add overlays in `nixos/configuration.nix` instead.
- Catppuccin Mocha comes from the catppuccin flake. HM sets `autoEnable = true`, so every enabled HM program is themed automatically — don't set per-app themes by hand (bat/btop/lazygit are enabled as HM programs precisely so they get themed). System targets (TTY/Plymouth) are enrolled explicitly with `autoEnable = false`.
- nixvim deliberately evaluates its own nixpkgs instance (`programs.nixvim.nixpkgs.source = inputs.nixpkgs`).
- Pre-commit hooks (defined in flake.nix, run by `nix flake check` and on commit): nixfmt, statix, deadnix, shellcheck (`scripts/*.sh` only — the scripts under `pkgs/` are shebang-less `writeShellApplication` fragments, which shellchecks them at build time instead), prettier (yaml/markdown, excluding `secrets/`), sops-encrypted, plus standard hygiene hooks. The root `.pre-commit-config.yaml` is a gitignored symlink generated by the dev shell.
- Git: **work directly on `main` — do not create a branch to commit.** This is a single-user config repo with no human PR workflow and CI disabled, so a branch just leaves work stranded behind a merge the owner has to do by hand. Commit to `main` when asked to commit; `nix flake check` is the gate that would otherwise be a review. (A `claude/*` branch on the remote is a bot-opened PR branch — leave it alone.)
- Git: commits are GPG-signed by default (key on a YubiKey — a touch may be required). SSH remote operations also need the YubiKey; the `gh` CLI is authenticated and is the reliable path for GitHub API/HTTPS operations. Commit style: short imperative subject line, then a body explaining the why (see `git log`).
- `pkgs.stable` = nixpkgs 26.11; the primary channel is nixos-unstable.

## Model routing

The user-level `model-routing` skill has the table. Module edits are Sonnet at medium, and `nix flake check -v` is the test. Anything touching boot, disko, LUKS, sops secrets or flake inputs is planned on Opus at high and reviewed by Codex. Check that an option exists in the pinned nixpkgs before using it: models invent NixOS options.
