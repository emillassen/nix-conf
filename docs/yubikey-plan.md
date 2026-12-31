# YubiKey setup plan

> Research report from 2026-12-07, kept as the plan behind the YubiKey entry in [`TODO.md`](../TODO.md). Versions, option names and upstream status are as of that date and the `flake.lock` pinned then: recheck them before acting on a phase. Nothing here has been through `nix flake check` yet. Corrected on 2026-12-22 where the inventory or the pinned versions had overtaken it. For Phase 1, [`secrets-rekey-plan.md`](secrets-rekey-plan.md) is the procedure to follow; this file only has the reasoning.

## Summary: FIDO2 takes over, OpenPGP keeps signing

The best late-2026 YubiKey setup for this laptop is a hybrid, not a clean break from PGP. **FIDO2 becomes the YubiKey's main job.** That means `ed25519-sk` keys for SSH, passkeys for GitHub, FIDO2 two-step login for Bitwarden, pam_u2f for sudo, polkit and the lock screen, and `systemd-cryptenroll` slots for LUKS, each enrolled separately on two keys. **OpenPGP shrinks to git commit signing**, plus mail or `pass` if those are in use. For someone who signs every commit with `pull.rebase = true`, OpenPGP's cached touch policy and its one-subkey-on-both-cards property still beat SSH signing. Secrets stay on age, but the YubiKey is not the fix there. **The most urgent change is that `~/.config/sops/age/keys.txt` is readable by every process the user runs, and it is the only recipient of every secret, `luks.yaml` included.** One user-level compromise (a malicious extension, a poisoned package, a misbehaving agent) yields the disk passphrase, the login password hash and the NAS credentials, and the ciphertexts sit in a public repo forever. Replace that file with a root-only post-quantum machine key and an offline backup key, rotate the data key and the secret values, and add a YubiKey age recipient only once a post-quantum age-plugin-yubikey reaches nixpkgs and passes an end-to-end test. Then work through accounts, SSH, git, PAM and LUKS in that order. The current keys (firmware 5.4.3) are kept, decided 2026-12-10; replacing them later means enrolling every FIDO2 credential again, because enrollments never move from one key to another.

## One user-readable file unlocks the disk, the password and the NAS

The repo's `nixos/common/sops.nix` points `sops.age.keyFile` at the user's home. `.sops.yaml` lists that one X25519 key as the sole recipient of `smb.yaml`, `system.yaml` and `luks.yaml`. The install script fetches the same key from the password manager and copies it into the new home directory. So that one file is the editing key, the boot-time decryption key and the only recovery path all at once. At rest, LUKS protects it. While the machine runs, it is exactly as exposed as a browser cookie: **every process running as the user can read it**, and one exfiltrated copy decrypts every past and future version of every secret in git history. A YubiKey recipient for the human removes that single point of failure, but it is not where most of the benefit comes from. **The decisive step is moving the system's decryption key to a root-only path.** It does not need to be hardware-backed to get most of the benefit.

The public repo raises the stakes. age v1.4.0 (2026-12-01) says plainly that "Your files encrypted with legacy keys could become retroactively decryptable in the future, sooner than most of us anticipated", deprecates X25519 and SSH recipients, and makes post-quantum keys the `age-keygen` default ([age v1.4.0](https://github.com/FiloSottile/age/releases/tag/v1.4.0)). sops-nix's README, updated 2026-12-05, adds that **a secret encrypted to both a post-quantum and a classical recipient "is not post-quantum safe"**, and that GPG and SSH keys are not post-quantum safe ([sops-nix README](https://github.com/Mic92/sops-nix/blob/master/README.md)). Every historical ciphertext of `secrets/*.yaml` is already public, so "harvest now, decrypt later" applies directly. That rules out converting an SSH host key with ssh-to-age, and it rules out the classical `age1yubikey1…` recipient that age-plugin-yubikey 0.5.x produces.

### Three recipients, and the YubiKey is the last of them

The target layout has three age recipients, any one of which can decrypt:

| Recipient                        | Where it lives                                                                              | Used for                                             |
| -------------------------------- | ------------------------------------------------------------------------------------------- | ---------------------------------------------------- |
| Machine key (`age1pq1…`)         | root:root 0600 at `/var/lib/sops-nix/key.txt`                                               | decrypting at activation                             |
| Backup key (`age1pq1…`)          | only in the password manager and on the offline encrypted USB that holds the OpenPGP master | recovery, and decrypting `luks.yaml` at install time |
| YubiKey identity (`age1tagpq1…`) | the YubiKey's PIV applet, one identity per key                                              | editing (added later)                                |

**A dedicated machine key is better than the SSH host key here.** fw13 does not run sshd. NixOS generates host keys in `sshd-keygen.service` at `multi-user.target`, which is after the activation that decrypts the `neededForUsers` password hash. And an SSH recipient can never be post-quantum ([sops-nix default.nix](https://github.com/Mic92/sops-nix/blob/master/modules/sops/default.nix), [nixpkgs sshd.nix](https://github.com/NixOS/nixpkgs/blob/nixos-unstable/nixos/modules/services/networking/ssh/sshd.nix)).

**A YubiKey cannot be the machine key.** Activation runs with no TTY and no pinentry. The sops-nix maintainer calls unlocking secrets with a security key at boot "just not well supported through multiple layers of NixOS", and the pinentry request is still open ([sops-nix #976](https://github.com/Mic92/sops-nix/issues/976), [#797](https://github.com/Mic92/sops-nix/issues/797)).

This host uses the activation-script path (`useSystemdActivation` defaults to false without sysusers or userborn). `setupSecretsForUsers` runs before `users`, so the key must be on the root filesystem, and `/var/lib` is.

Leave the machine key off `luks.yaml`. The running system never needs that file, which is exactly why `sops.nix` already declines to declare it.

Changing recipients is not enough on its own, because **sops keeps the same data key across `updatekeys`**. The old file key still decrypts the old ciphertext in history, and that ciphertext yields the data key, which would still decrypt the new files. sops' own documentation says that when keys are removed "it is recommended to rotate the data key", using `sops rotate` ([sops docs: key management](https://github.com/getsops/docs/blob/main/content/en/docs/usage/key-management/_index.md)). Rotating the data key protects future commits. Only **rotating the secret values** (SMB password, login password, LUKS passphrase) makes the copies already in history worthless.

The YubiKey leg is the least mature part. sops has handled age plugins natively since 3.10, and the pinned sops is 3.13.3, which also parses `age1pq1` ([sops CHANGELOG](https://github.com/getsops/sops/blob/main/CHANGELOG.md)). age-plugin-yubikey 0.5.x produces only classical P-256 recipients. Version **0.6.0** (2026-12-03), which the pinned nixpkgs has as of 2026-12-22, defaults to hybrid ML-KEM-768 + P-256 `age1tagpq1` recipients. Encrypting to them needs an `age-plugin-tagpq` binary on `PATH`, and identity files from 0.5.x cannot decrypt to them ([age-plugin-yubikey CHANGELOG](https://github.com/str4d/age-plugin-yubikey/blob/main/CHANGELOG.md), [README](https://github.com/str4d/age-plugin-yubikey/blob/main/README.md)). No one has reported sops 3.13.3 working end to end with `age1tagpq1`. **Recommendation: launch with the machine and backup keys only. Edit through the root-only machine key, gated by sudo. Add the YubiKey recipients when 0.6 has survived the test listed in the last section.** The tradeoff: until then, editing a secret needs sudo, not a YubiKey touch.

For the interim editing path, sops 3.13.3 runs `SOPS_AGE_KEY_CMD` by splitting it with shlex and exec'ing it directly, with no shell, and reads the identity from its stdout ([sops keysource.go v3.13.3](https://github.com/getsops/sops/blob/v3.13.3/age/keysource.go)). So the following should work, and sudo will prompt on the terminal (or for a touch, once pam_u2f is on):

```sh
SOPS_AGE_KEY_CMD="sudo cat /var/lib/sops-nix/key.txt" sops edit secrets/smb.yaml
```

The NixOS side is three lines in `nixos/common/sops.nix`:

```nix
sops.age = {
  keyFile = "/var/lib/sops-nix/key.txt"; # root:root 0600, on the root fs
  generateKey = false;
  sshKeyPaths = [ ]; # already empty here (no sshd); explicit so it stays that way
};
```

`.sops.yaml` (public keys only, which are safe to commit):

```yaml
keys:
  - &machine age1pq1... # /var/lib/sops-nix/key.txt
  - &backup age1pq1... # offline: password manager + encrypted USB
  # later, with age-plugin-yubikey >= 0.6 (tagpq): &yk_a age1tagpq1..., &yk_b age1tagpq1...
creation_rules:
  - path_regex: (smb|system)\.yaml$
    key_groups:
      - age: [*machine, *backup]
  - path_regex: luks\.yaml$
    key_groups:
      - age: [*backup]
```

`scripts/pre-install-secrets.sh` keeps its two-phase shape. The `fetch` phase decrypts `luks.yaml` with the backup key. The `install` phase writes the machine key to `/mnt/var/lib/sops-nix/key.txt` as root, mode 0600, so it no longer depends on the user's home or the pinned uid.

## FIDO2 replaces gpg-agent for SSH, sudo, disk unlock and logins

Official and practitioner guidance has converged on FIDO2 for everything except OpenPGP's own niche. GitHub documents only `ssh-keygen -t ed25519-sk` as its hardware-key path. Yubico's SSH guide covers only FIDO2. Filippo Valsorda's own yubikey-agent README concedes that `resident` plus `verify-required` FIDO2 keys achieve "a similar setup". OpenSSH changed FIDO handling in every 2026 release from 10.3 to 10.6, while GnuPG's ticket for sk-key support has sat at Low priority since 2021 ([GitHub Docs](https://docs.github.com/en/authentication/connecting-to-github-with-ssh/generating-a-new-ssh-key-and-adding-it-to-the-ssh-agent), [Yubico](https://developers.yubico.com/SSH/Securing_SSH_with_FIDO2.html), [yubikey-agent](https://github.com/FiloSottile/yubikey-agent), [OpenSSH 10.6](https://www.openssh.com/txt/release-10.6), [GnuPG T5494](https://dev.gnupg.org/T5494)).

### SSH: one resident ed25519-sk key per YubiKey, and every target accepts it

An sk key splits into a per-device secret that never leaves the token and a "key handle" in a file on disk. With `-O resident`, the handle also lives on the token behind the FIDO2 PIN, so `ssh-keygen -K` rebuilds it on a new machine ([OpenSSH 8.2](https://www.openssh.com/txt/release-8.2), [8.4](https://www.openssh.com/txt/release-8.4)).

The trade against the current OpenPGP auth subkey is clear:

- **What FIDO2 gives up:** the OpenPGP subkey is one key on both cards and one `authorized_keys` line, while sk keys cannot be cloned, so every host and GitHub get two public keys.
- **What FIDO2 gains:** the private key was generated inside the device and never existed anywhere else. It needs a touch per connection. It ends gpg-agent's SSH quirks (`updatestartuptty` on every connection, and `learn --force` when switching cards) ([nixpkgs gnupg.nix](https://github.com/NixOS/nixpkgs/blob/master/nixos/modules/programs/gnupg.nix), [drduh](https://github.com/drduh/YubiKey-Guide)). And SSH stops depending on the offline-master workflow, which is what eventually allows OpenPGP to be retired.

For a handful of hosts declared in Nix, two lines per host is a small price.

**Every target already accepts sk keys:**

- **GitHub** accepts them and always requires a touch ([GitHub changelog 2021-05-10](https://github.blog/changelog/2021-05-10-ssh-authentication-with-security-keys/)).
- **NixOS LAN hosts** run OpenSSH 10.6p2 ([nixpkgs openssh](https://github.com/NixOS/nixpkgs/blob/master/pkgs/tools/networking/openssh/default.nix)).
- **The MiSTer.** The current MiSTer Linux image (release 20261203) runs **OpenSSH 8.6p1, not dropbear**, and lists `sk-ssh-ed25519@openssh.com` among its default accepted algorithms ([Linux_Image_Creator_MiSTer](https://github.com/MiSTer-devel/Linux_Image_Creator_MiSTer)).

`misterzine-jellyfin-update` has its own passphrase-less software key. That was for its hourly timer, which was removed on 2026-12-11 (it ran the newest upstream tag's build scripts unattended); the update is now run by hand, so the MiSTer can take the sk keys like every other host and that key can go.

The key generation, run once per YubiKey with only that key plugged in:

```sh
ykman fido access change-pin   # set a real FIDO2 PIN first (also needed for LUKS, passkeys)
ssh-keygen -t ed25519-sk -O resident -O application=ssh:yk-a -C yk-a -f ~/.ssh/id_ed25519_sk_yk-a
# swap keys, repeat with ssh:yk-b / yk-b
```

**Touch-only (no `verify-required`) is the recommended default.** GitHub documents no check of the user-verification bit, so a PIN there would only ever be enforced by the client. `verify-required` costs a PIN on every `git fetch`, because ssh-agent zeroes the PIN after each signature ([OpenSSH ssh-agent.c](https://github.com/openssh/openssh-portable/blob/master/ssh-agent.c)). Since 8.4, a resident key already needs the PIN to be downloaded off a stolen token. If a LAN host deserves more, prefix its `authorized_keys` line with `verify-required`; OpenSSH 8.4+ and the MiSTer's 8.6 enforce it server-side ([sshd_config(5)](https://man.openbsd.org/sshd_config.5)).

**The agent has to change**, because gpg-agent cannot hold sk keys: its key table has no `sk-` types ([gnupg command-ssh.c](https://github.com/gpg/gnupg/blob/master/agent/command-ssh.c)). NixOS also asserts that `programs.ssh.startAgent` and `programs.gnupg.agent.enableSSHSupport` cannot both be on.

For touch-only keys, no agent is needed at all. `ssh` reads the handle file and asks for the touch itself. That allows a **two-step cutover**:

1. Leave `enableSSHSupport` on, and route hosts to the sk files with Home Manager's `programs.ssh.settings`. In the pinned Home Manager, `matchBlocks` is a deprecated alias for `settings`, which takes ssh_config directive names ([HM ssh.nix @ pinned rev](https://github.com/nix-community/home-manager/blob/295f61acff826eaff102259e13a929d6d35bea12/modules/programs/ssh.nix)).
2. After a few weeks without falling back, set `enableSSHSupport = false` and remove the OpenPGP auth public key from GitHub and the hosts.

```nix
# home-manager
programs.ssh = {
  enable = true;
  enableDefaultConfig = false;
  settings = {
    "github.com" = {
      IdentityFile = [ "~/.ssh/id_ed25519_sk_yk-a" "~/.ssh/id_ed25519_sk_yk-b" ];
      IdentitiesOnly = true;
    };
    # one block per LAN host / the MiSTer, same two IdentityFile entries
  };
};
```

If GUI git clients need graphical touch or PIN prompts, Home Manager master's `services.ssh-agent` gained `askpassword.enable`/`askpassword.program`, designed for FIDO2 prompts, on 2026-12-02 ([HM ssh-agent.nix master](https://github.com/nix-community/home-manager/blob/master/modules/services/ssh-agent.nix)). The Home Manager revision pinned in this flake has it as of 2026-12-22. The NixOS alternative is `programs.ssh.startAgent = true` with an explicit `programs.ssh.enableAskPassword = true`. Its default follows `services.xserver.enable`, which this config never sets. Plasma 6 already makes `askPassword` ksshaskpass, which has handled sk prompts since March 2024 ([nixpkgs ssh.nix @ pinned rev](https://github.com/NixOS/nixpkgs/blob/7687e73ff4391c39d61e37f5628756e47bfb0cdf/nixos/modules/programs/ssh.nix), [ksshaskpass MR 9](https://invent.kde.org/plasma/ksshaskpass/-/merge_requests/9)).

**Skip PIV for SSH.** yubikey-agent's last commit was 2022-12-31. It has no Ed25519, setup is reported broken on firmware 5.7, and it takes exclusive access that locks out gpg-agent ([yubikey-agent issues](https://github.com/FiloSottile/yubikey-agent/issues)).

### LUKS: add two FIDO2 slots, keep the passphrase, leave disko alone

nixpkgs removed scripted stage 1 on 2026-10-04, and with it every `boot.initrd.luks.devices.<name>.fido2.*` and `fido2Support` option. Setting any of them is now an evaluation error. The supported path is a `systemd-cryptenroll` keyslot on the existing LUKS2 header ([luksroot.nix](https://github.com/NixOS/nixpkgs/blob/master/nixos/modules/system/boot/luksroot.nix)). The initrd already carries the FIDO2 token plugin and libfido2, because `boot.initrd.systemd.fido2.enable` defaults to on ([systemd/fido2.nix](https://github.com/NixOS/nixpkgs/blob/master/nixos/modules/system/boot/systemd/fido2.nix)). Disko only creates the container at install time, so `nixos/disks.nix` stays untouched.

`systemd-cryptenroll` defaults to client PIN **and** touch ([systemd-cryptenroll(1)](https://www.freedesktop.org/software/systemd/man/latest/systemd-cryptenroll.html)). **Keep both, because autologin makes LUKS the only gate to the desktop.** With a nano that lives in the laptop, the FIDO2 PIN effectively becomes the disk passphrase. Enrolling without a PIN would let anyone holding the laptop boot straight into the session. Do not touch the new per-device `timeout` option either: it powers the machine off. The knob wanted here is crypttab's `token-timeout=`, which defaults to 30 s and falls back to the passphrase ([crypttab(5)](https://www.freedesktop.org/software/systemd/man/latest/crypttab.html)).

```nix
boot.initrd.luks.devices."crypted".crypttabExtraOpts = [
  "password-echo=no"   # existing; also hides the FIDO2 PIN
  "fido2-device=auto"
  "token-timeout=10s"  # faster passphrase fallback when the key is in a drawer
];
# boot.loader.systemd-boot.editor = false is already set in configuration.nix (2026-12-10)
```

```sh
ls -l /dev/disk/by-partlabel/   # disko's label for this layout should be disk-nvme0n1-luks; confirm
sudo systemd-cryptenroll --fido2-device=auto /dev/disk/by-partlabel/disk-nvme0n1-luks   # key A alone
sudo systemd-cryptenroll --fido2-device=auto /dev/disk/by-partlabel/disk-nvme0n1-luks   # key B alone
sudo systemd-cryptenroll /dev/disk/by-partlabel/disk-nvme0n1-luks   # expect: password + 2x fido2
```

The pinned nixpkgs carries systemd **262.2**. Only the unreleased 263 shows "plug in or touch your token" through Plymouth ([systemd NEWS](https://github.com/systemd/systemd/blob/main/NEWS)), so on 262 a boot waiting for a touch looks like a hang until the LED is noticed. Skip TPM2 entirely. There is no Secure Boot, the initrd is unsigned, and the default PCR mask has been empty since systemd 258, so a TPM slot here would mostly auto-unlock for a thief ([systemd NEWS](https://github.com/systemd/systemd/blob/main/NEWS)).

### PAM: opt in per service, and never on the login stack

`security.pam.u2f.enable` turns pam_u2f on for **every** PAM service, because each service's `u2f.enable` defaults to the global value. Per-service rules still read the global `settings` ([nixpkgs pam.nix @ pinned rev](https://github.com/NixOS/nixpkgs/blob/7687e73ff4391c39d61e37f5628756e47bfb0cdf/nixos/modules/security/pam.nix)). The safer design is to leave the global switch off and opt in for sudo, polkit-1 and the `kde` lock screen. That keeps it away from `login`, which the login screen (Plasma Login Manager, SDDM before it) substacks. A config that put u2f before unix there hit a deadlock: the greeter collected the password, then PAM blocked on a touch the greeter never asked for ([nixos-configs#526](https://github.com/NireBryce/nixos-configs/pull/526)).

Use `sufficient`, not `required`. fprintd is already `sufficient` on these stacks, so a touch is no weaker than a fingerprint, and the password always remains a way in.

```nix
security.pam = {
  u2f = {
    enable = false; # global off: opt in per service below
    control = "sufficient";
    settings = {
      cue = true;
      origin = "pam://fw13"; # pin it so a hostname change keeps credentials valid
      appid = "pam://fw13";
      authfile = ./u2f_keys; # key handles + public keys, no secrets
    };
  };
  services = {
    sudo.u2f.enable = true;
    polkit-1.u2f.enable = true;
    kde.u2f.enable = true; # drop if the lock screen's password path stalls (test)
  };
};
environment.systemPackages = [ pkgs.pam_u2f ]; # pamu2fcfg; only auto-added when the global enable is on
```

`pamu2fcfg -o pam://fw13 -i pam://fw13 > u2f_keys` writes the first key. `pamu2fcfg -n -o pam://fw13 -i pam://fw13` prints the second key's entry without the username; append it to the same line. The mapping file holds key handles and public keys, which are useless without the physical token ([pam_u2f(8)](https://developers.yubico.com/pam-u2f/Manuals/pam_u2f.8.html)). It also names the account, which this repo already exposes, so committing it is a judgement call, not a leak. Keeping it in `/etc` works just as well. Never combine `nouserok` with `required`. Keep a root shell open while switching.

### GitHub and Bitwarden: passkeys on both keys, recovery codes on paper

On GitHub, register both YubiKeys as **passkeys**. A passkey satisfies the password and 2FA together, works for sudo mode, and existing security-key 2FA registrations can be upgraded in place ([GitHub Docs: passkeys](https://docs.github.com/en/authentication/authenticating-with-a-passkey/about-passkeys)). Upload each sk public key as an **Authentication** key.

On Bitwarden, register both keys for FIDO2 two-step login. Bitwarden's "log in with passkey" can also unlock the vault through PRF on a YubiKey 5, but **passkey login bypasses two-step login**, the documented support is Chromium-based browsers, and the extension must be popped out on Linux ([Bitwarden: log in with passkeys](https://bitwarden.com/help/login-with-passkeys/)). The conservative choice is master password plus FIDO2 two-step, with passkey login off. If passkey login goes on, the FIDO2 PIN becomes the vault's real secret.

Hardware-key passkeys are device-bound and cannot be backed up. So GitHub's recovery codes and Bitwarden's recovery code go on paper, stored with the offline backup, **not only inside the vault they recover**. A site that offers only TOTP and matters (primary email, say) belongs on the YubiKey's OATH applet on both keys, not in Bitwarden, where it would share a vault with the password.

## Git signing stays OpenPGP because every rebase re-signs every commit

The notes disagree here.

- **The git-signing and SSH research both say keep OpenPGP signing.**
- **The hardware/accounts research says move git signing to SSH**, as part of "keep PGP, but stop extending it".

**The deciding evidence is this repo's own git config.** `pull.rebase = true` and `commit.gpgSign = true` (through `signByDefault`) mean every `git pull` over unpushed local commits rewrites them and re-signs each one. Coding agents commit on `main` here, too.

- **FIDO2 SSH signing costs one touch per signature, with no caching.** Yubico says FIDO2 keys "will always require a physical touch" and that ssh-agent does not cache the PIN ([Yubico: Securing git with SSH and FIDO2](https://developers.yubico.com/SSH/Securing_git_with_SSH_and_FIDO2.html)). A ten-commit rebase means ten touches.
- **The OpenPGP applet's `cached` touch policy holds a touch for 15 seconds** ([ykman OpenPGP commands](https://docs.yubico.com/software/yubikey/tools/ykman/OpenPGP_Commands.html)).
- **The `no-touch-required` escape hatch is unproven.** `ssh-keygen -Y verify` ignores the flag locally, GitLab shows such commits as Unverified, and no source establishes what GitHub does ([GitLab #545178](https://gitlab.com/gitlab-org/gitlab/-/issues/545178)).
- **Two cards favour OpenPGP.** The same signing subkey is already on both cards (but not in the offline backup, see the recovery table). SSH signing would need one key per YubiKey, two GitHub Signing Key uploads and two `allowed_signers` lines.

**The case for switching:**

- Subkey renewal from the offline master is a chore every two years in drduh's scheme ([drduh/YubiKey-Guide](https://github.com/drduh/YubiKey-Guide)).
- The pinned nixpkgs ships **GnuPG 2.4.9** ([nixpkgs gnupg @ pinned rev](https://github.com/NixOS/nixpkgs/blob/7687e73ff4391c39d61e37f5628756e47bfb0cdf/pkgs/by-name/gn/gnupg/package.nix)), a series GnuPG declared end-of-life in the 2.5.24 announcement ([GnuPG 2.5.24](https://lists.gnupg.org/pipermail/gnupg-announce/2026q3/000516.html)).
- The December 2025 gpg.fail disclosure found 11 bugs in GnuPG ([LWN](https://lwn.net/Articles/1054220/)). Those bugs are mostly in parsing attacker-supplied data, though. Signing your own commits with an Ed25519 card key exposes little of that surface, and the same Ed25519-on-hardware layout is what GnuPG/Debian maintainer Simon Josefsson defends ([oss-security](https://www.openwall.com/lists/oss-security/2025/12/31/9)). Ed25519 OpenPGP keys also fall outside the EUCLEAK advisory, which names ECDSA ([YSA-2024-03](https://www.yubico.com/support/security-advisories/ysa-2024-03/)).

**Switching later costs nothing.** Since 2024-12-10, GitHub stores a verification record at push time, so rotating or removing a key never turns old commits Unverified ([GitHub changelog](https://github.blog/changelog/2024-12-10-persistent-commit-signature-verification-is-generally-available/)).

**Recommendation:** keep OpenPGP signing, make it explicit, and set the signature slot to cached touch:

```nix
programs.git.signing = {
  format = "openpgp"; # null under stateVersion >= 25.05; currently relies on git's default
  key = "<existing signing key id>";
  signByDefault = true;
};
```

```sh
ykman openpgp keys set-touch sig cached   # one touch covers a 15 s burst of signatures
```

Revisit at the next subkey expiry. If renewal is the moment you would rather not face, that is the time to switch. **Plan B** is a dedicated touch-only `ed25519-sk` key per YubiKey, uploaded to GitHub as a **Signing Key**, with `signing.format = "ssh"`, `signing.key` pointing at the key file, and both public keys in `signing.allowedSigners` (present at the pinned Home Manager revision) so that `git log --show-signature` verifies locally ([git gpg.adoc](https://raw.githubusercontent.com/git/git/master/Documentation/config/gpg.adoc), [GitHub Docs](https://docs.github.com/en/authentication/connecting-to-github-with-ssh/adding-a-new-ssh-key-to-your-github-account)). Do not use gitsign or X.509. GitHub shows gitsign commits as Unverified because the Sigstore root is not in its trust store, and gitsign needs a browser OIDC login and publishes the email address to a public log ([gitsign README](https://github.com/sigstore/gitsign/blob/main/README.md)).

## Two keys enrolled everywhere, because only OpenPGP can be cloned

**Check the firmware before buying or enrolling anything** (`ykman info`). Firmware cannot be upgraded.

- **Keys older than 5.7 are covered by EUCLEAK.** The ECDSA side channel hits FIDO credentials hardest. Exploiting it needs the physical key, lab equipment and skill, and Yubico rates it Moderate ([YSA-2024-03](https://www.yubico.com/support/security-advisories/ysa-2024-03/), [NinjaLab](https://ninjalab.io/eucleak/)).
- **Those keys also have less room:** 25 passkey slots instead of 100, and no PIV Ed25519 ([Yubico 5.7 specifics](https://docs.yubico.com/hardware/yubikey/yk-tech-manual/yk5-firmware-5.7.html)).
- **What to buy:** two YubiKey 5 Series keys on 5.7.4 or newer, preferably 5.8, which adds CTAP 2.3 and fewer PIN prompts ([Yubico 5.8 specifics](https://docs.yubico.com/hardware/yubikey/yk-tech-manual/yk5-firmware-5.8.html)). The Bio FIDO Edition has no OpenPGP, and the Bio Multi-protocol Edition is sold only through YubiKey as a Service.

**Decided 2026-12-10: keep the current keys.** Key A is a YubiKey 5C NFC on firmware 5.4.3. EUCLEAK needs the stolen key, lab equipment and skill, and the setup needs fewer than 25 discoverable credentials (the SSH resident key and the GitHub passkey; LUKS, pam_u2f and Bitwarden two-step are non-resident). Replacing them later means enrolling every FIDO2 credential again.

The inventory (TODO item 0) found that the offline backup holds only the master key and the stray encryption subkey `51A784B007FBE987`. The three subkeys in use exist only on the two YubiKeys and cannot be copied to a third. A replacement card therefore gets **new** subkeys, issued from the offline master in one air-gapped session: back the new ones up before `keytocard`, publish the updated public key (GitHub included) and revoke the lost ones. Anything encrypted to the current encryption subkey is unreadable once both cards are gone, so re-encrypt what matters while one still works. Afterwards, run `gpg-connect-agent "scd serialno" "learn --force" /bye` to repoint the local stubs ([drduh](https://github.com/drduh/YubiKey-Guide)).

The backup model is **Key A** for daily use and **Key B** kept off-site.

| Credential                 | How Key B gets it                                            | If both keys are lost                                                                      |
| -------------------------- | ------------------------------------------------------------ | ------------------------------------------------------------------------------------------ |
| OpenPGP S/E/A subkeys      | already on it (same three subkeys)                           | issue new subkeys from the offline master; data encrypted to the old one is lost           |
| SSH `ed25519-sk`           | separate key; second line in `authorized_keys` and on GitHub | the password manager still holds the GitHub login; re-enroll; the MiSTer needs its SD card |
| GitHub passkey             | registered separately                                        | GitHub recovery codes (paper)                                                              |
| Bitwarden FIDO2 two-step   | registered separately                                        | Bitwarden recovery code (paper) + master password; the CLI needs an API key (no FIDO2)     |
| LUKS                       | second `systemd-cryptenroll` slot                            | passphrase slot (its value lives in `luks.yaml`, decryptable with the backup age key)      |
| pam_u2f                    | second credential in `u2f_keys`                              | password                                                                                   |
| age-plugin-yubikey (later) | separate PIV identity, second recipient                      | backup age key                                                                             |
| OATH TOTP seeds            | scan the QR code into both at enrolment                      | site recovery codes                                                                        |

Keep a plain list in the password manager of which services have Key A, Key B or both enrolled. Yubico's own advice to "deregister lost or stolen keys promptly from all services" presumes such a list exists ([YSA-2024-03](https://www.yubico.com/support/security-advisories/ysa-2024-03/)). Enroll Key B in the same sitting whenever possible, and bring it home quarterly to catch up from the list.

Per-key hardening follows from the ykman documentation ([ykman OpenPGP](https://docs.yubico.com/software/yubikey/tools/ykman/OpenPGP_Commands.html), [ykman config](https://docs.yubico.com/software/yubikey/tools/ykman/Config_Commands.html)):

1. Set a FIDO2 PIN.
2. Change the OpenPGP user PIN, admin PIN and reset code from their defaults.
3. Set the touch policies: `sig cached`, `aut on` while the auth subkey is still used, `enc on`.
4. Disable OTP with `ykman config usb -d OTP` if Yubico OTP and challenge-response go unused, which stops stray strings when the key is brushed.

**Never disable FIDO2 or U2F.** If you set a configuration lock code, store it with the offline backup.

## Eight phases, ordered so nothing can lock you out

The order follows exposure removed per hour of risk. The secrets re-key comes first because it needs no YubiKey at all and closes the biggest hole, and it can run while new keys are in the post. LUKS comes last because it touches boot. Per this repo's model-routing rules, the sops and LUKS phases are planned at high effort and get an independent review before `nix flake check -v` and a switch.

| Phase             | Do                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                               | Gate before moving on                                                                               |
| ----------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------- |
| 0. Inventory      | `ykman info`, `ykman openpgp info` (touch policies), `gpg --card-status`, `gpg -K` (subkey expiry); open the offline master backup to prove it still decrypts; keys kept (5.4.3)                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                 | backup opens; firmware known                                                                        |
| 1. Secrets        | create machine key (`sudo install -d -m700 /var/lib/sops-nix && sudo age-keygen -o /var/lib/sops-nix/key.txt`) and backup key (in tmpfs `/tmp`, then into the password manager and the offline USB); add both to `.sops.yaml` alongside the old key; `sops updatekeys secrets/*.yaml`; switch `keyFile`; reboot; remove the old key from `.sops.yaml`; `updatekeys` again, then `sops rotate -i` each file; `users.mutableUsers = false`, tested, then a reboot and a login; rotate the login password hash, the SMB password and the LUKS passphrase (new slot, boot, then remove the old slot), writing the new values with sops; delete the old key file and its password-manager item. The install script changes together with `keyFile`. Commands: `secrets-rekey-plan.md` | `sops-secrets-validation` passes after a reboot; old key gone everywhere                            |
| 2. Accounts       | GitHub passkeys ×2; Bitwarden FIDO2 two-step ×2; recovery codes on paper; start the enrollment list                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                              | can log in to both with each key alone; a fresh `bw` CLI login works                                |
| 3a. SSH, parallel | sk key per YubiKey; public keys to GitHub, LAN hosts and the MiSTer; `programs.ssh.settings` with `IdentitiesOnly`; gpg-agent SSH stays on as fallback                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                           | weeks of daily use with no fallback                                                                 |
| 3b. SSH, cutover  | `programs.gnupg.agent.enableSSHSupport = false`; optional agent with askpass; remove the OpenPGP auth key from GitHub and hosts                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                  | `ssh -T git@github.com`, every host, with each key alone, no multiplexing and no software key       |
| 4. Git            | `signing.format = "openpgp"`; `set-touch sig cached` on both keys                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                | a signed commit shows Verified on GitHub                                                            |
| 5. PAM            | per-service u2f for sudo, polkit-1, kde; `u2f_keys` with both keys; root shell open during the switch                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                            | sudo (after `sudo -k`), polkit and the lock screen by touch alone with each key, then by password   |
| 6. LUKS           | `systemd-cryptenroll` ×2; `crypttabExtraOpts` (`editor = false` already done)                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                    | three cold boots: key A and key B by PIN and touch alone, no key (passphrase after `token-timeout`) |
| 7. Steady state   | quarterly Key B catch-up; renew subkeys before expiry or switch signing to Plan B; add `age1tagpq1` YubiKey recipients once age-plugin-yubikey 0.6 is tested with sops                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                           | —                                                                                                   |

The order inside Phase 1 matters. **Place `/var/lib/sops-nix/key.txt` before switching `keyFile`.** `setupSecretsForUsers` runs before `users`, and a missing key fails the password-hash decryption on that activation. **Keep the old key until the reboot has succeeded with the new one.**

**Turn `users.mutableUsers` off before rotating the login password, and only after the machine key works.** With the default (`true`), NixOS applies `hashedPasswordFile` only when it creates the user; for an existing user the activation script (`update-users-groups.pl` in the pinned nixpkgs) keeps the hash already in `/etc/shadow`, so a new `emil_password_hash` would change nothing. With `false`, every activation writes the declared hash, which is what makes the sops value the one source of truth. The cost is the failure mode: if the hash file is missing at activation (sops could not decrypt), the same script only warns and writes `!`, locking the account, and root, with no password declared, is locked too. The boot menu's previous generation is not a way back from that: it has `mutableUsers = true` and keeps the `!` already in `/etc/shadow`. With `editor = false` that leaves an open root shell or the installer USB (the runbook has the steps). That is why it comes after the reboot on the root-only machine key, when decryption no longer depends on the home directory, and why it goes in with `nh os test` first, with a root shell open, and `nh os boot` only after a password login has worked. The first such activation also drops any user or group added by hand rather than in the config; check `/etc/passwd` and `/etc/group` first. Until then, a password change has to go through `chpasswd -e` as well as sops.

The value rotation is what actually ends the exposure in public history. Re-encryption alone does not.

None of this changes `scripts/setup-yubikey.sh`, which stays the OpenPGP provisioning path.

## What only your hardware can answer, and what stays unverified

These are tests only the physical keys and this laptop can settle. Run each one before relying on the step it guards:

| Test                                                                                      | Why it can't be settled on paper                                                                                                  |
| ----------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------- |
| Firmware and touch policies (`ykman info`, `ykman openpgp info`)                          | which EUCLEAK, capacity and Ed25519 limits apply depends on the unit                                                              |
| `ssh-keygen -t ed25519-sk` succeeds on each key                                           | needs firmware ≥ 5.2.3                                                                                                            |
| sk login to the MiSTer (after fixing `/root/.ssh` permissions as `--setup-ssh` does)      | 8.6p1 support was inferred from the binary's strings, never tested live                                                           |
| `IdentitiesOnly` sk files work while `SSH_AUTH_SOCK` still points at gpg-agent (Phase 3a) | the transition design rests on ssh falling back to the file                                                                       |
| yubikey-touch-detector notifies on FIDO2 touches                                          | assumed from the tool's design                                                                                                    |
| ksshaskpass prompts reach the Wayland session from the agent unit                         | Home Manager imports `WAYLAND_DISPLAY`; the NixOS unit sets only `DISPLAY=fake`                                                   |
| Plymouth shows the FIDO2 PIN prompt on systemd 262                                        | the touch request is known to be invisible before 263; the PIN prompt is unconfirmed                                              |
| Cold boot with each key and with none                                                     | catches enrollments that miss the PIN step, which never unlock ([systemd#31443](https://github.com/systemd/systemd/issues/31443)) |
| sudo, polkit dialog and lock screen with u2f, key in and out                              | lock-screen stalls are inferred from the stack order; Plasma has a known extra-"Unlock"-click bug                                 |
| `SOPS_AGE_KEY_CMD="sudo cat …"` prompts correctly                                         | sops gives the command no stdin; sudo should use the TTY                                                                          |
| age-plugin-yubikey next to scdaemon                                                       | scdaemon can hold the card exclusively; the plugin stops it and retries                                                           |
| sops 3.13.x encrypting to `age1tagpq1` via `age-plugin-tagpq`, and decrypting with 0.6.x  | no end-to-end report exists                                                                                                       |
| Bitwarden PRF unlock in Firefox on Linux, if passkey login is wanted                      | only Chromium is documented                                                                                                       |

These findings remain unverified or inferred:

- whether GitHub checks the user-verification bit of sk signatures, or accepts `no-touch-required` signing keys as Verified;
- which credProtect level OpenSSH sets for resident keys;
- the exact `ykman fido` and `pamu2fcfg` flag spellings, which came partly from memory (confirm with `--help`);
- disko's partition label;
- whether kscreenlocker's dedicated `kde-u2f` authenticator has shipped in the Plasma that nixpkgs carries.

These option names were checked against the revisions pinned in `flake.lock`:

- **Home Manager:** `programs.git.signing.{format,key,signByDefault,allowedSigners}` and `programs.ssh.{settings,enableDefaultConfig}`.
- **nixpkgs:** `programs.gnupg.agent.enableSSHSupport`, `programs.ssh.{startAgent,enableAskPassword,askPassword}`, `boot.initrd.luks.devices.<n>.crypttabExtraOpts`, `boot.loader.systemd-boot.editor`, `security.pam.u2f.{enable,control,settings}` and `security.pam.services.<n>.u2f.enable`.
- **sops-nix:** `sops.age.{keyFile,generateKey,sshKeyPaths,plugins}`.
- **Package versions in the pinned nixpkgs:** sops 3.13.3, age 1.4.0, age-plugin-yubikey 0.6.0 (both rechecked 2026-12-22), systemd 262.2, OpenSSH 10.6p2, pam_u2f 1.4.0 and GnuPG 2.4.9.
- **Present since:** `services.ssh-agent.askpassword` was only on Home Manager master on 2026-12-07; the pinned revision has it as of 2026-12-22.

## Conclusion

The question "should I leave PGP?" turned out to matter less than an unrelated fact. The highest-value change on this laptop involves no YubiKey at all: it is taking a user-readable key out of the path that decrypts the disk passphrase stored in a public repo. Once that is fixed, the YubiKey's role splits cleanly by what each applet does well. FIDO2 is device-bound and per-site, which suits logins, sessions and disk unlock. OpenPGP is cloneable and cache-friendly, which suits a key that signs dozens of commits a day across two cards. age's PIV plugin waits on an end-to-end test. The FIDO2 credentials have a cost the OpenPGP setup never had: every enrollment happens twice and must be tracked. That makes the enrollment list and the paper recovery codes as much a part of the setup as any Nix option.

The setup is also built to shrink. Once SSH runs on sk keys and secrets on age, OpenPGP holds only the signing subkey, and the next expiry date becomes a natural decision point. Renew, or move to SSH signing with no loss of Verified history. Either way the 2021 air-gap ceremony stops being load-bearing for anything except that one signing subkey. The remaining risks all sit in software that is about to change: systemd 263's visible touch prompts and sops with age-plugin-yubikey 0.6. Each one makes a later phase easier, so none of them is a reason to delay the earlier ones.
