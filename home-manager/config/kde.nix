# KDE settings that Plasma keeps in files it also writes itself, so they are set
# key by key with kwriteconfig6 at every switch instead of owning the file
# (kded5rc also holds the Background Services toggled in System Settings).
{
  lib,
  pkgs,
  ...
}:
let
  # `away`: lock the session, turn the screen off and keep the laptop from
  # sleeping until it is unlocked again - for leaving a Claude Code Remote
  # Control session running. Running it again while it is active (from a
  # phone, say) ends it early. The inhibition is the same Plasma one the
  # tray's "Manually block sleep and screen locking" takes, held by
  # kde-inhibit for as long as the inner loop runs, so it cannot outlive it.
  # Lock state comes from org.freedesktop.ScreenSaver over the user bus rather
  # than loginctl, which needs a logind session that a launcher-started app's
  # scope does not belong to. busctl comes from the host's systemd.
  away = pkgs.writeShellApplication {
    name = "away";
    runtimeInputs = [
      pkgs.kdePackages.kde-cli-tools
      pkgs.kdePackages.libkscreen
    ];
    text = ''
      pidfile="''${XDG_RUNTIME_DIR:-/tmp}/away.pid"
      ss() { busctl --user call org.freedesktop.ScreenSaver /ScreenSaver org.freedesktop.ScreenSaver "$@"; }
      locked() { [ "$(ss GetActive 2>/dev/null)" = "b true" ]; }

      if [ "''${1:-}" = "--inner" ]; then
        echo "$$" >"$pidfile"
        trap 'rm -f "$pidfile"' EXIT
        trap 'exit 0' TERM INT
        ss Lock >/dev/null
        sleep 2
        kscreen-doctor --dpms off >/dev/null 2>&1 || true
        # Give the lock a moment to register, then hold until it is lifted.
        for _ in 1 2 3 4 5 6 7 8 9 10; do
          locked && break
          sleep 1
        done
        while locked; do
          sleep 5 &
          wait $!
        done
        exit 0
      fi

      if [ -s "$pidfile" ]; then
        pid=$(cat "$pidfile")
        if kill -0 "$pid" 2>/dev/null && grep -qa -- --inner "/proc/$pid/cmdline"; then
          kill "$pid"
          echo "away: stopped, normal power management is back"
          exit 0
        fi
      fi

      echo "away: locked, screen off, sleep blocked until you unlock (run again to stop)"
      exec kde-inhibit --power "$0" --inner
    '';
  };
in
{
  home.packages = [ away ];

  # Puts `away` in the launcher/KRunner, so it can be pinned to the panel or
  # given a global shortcut in System Settings.
  xdg.desktopEntries.away = {
    name = "Away";
    genericName = "Lock and stay awake";
    comment = "Lock, turn the screen off and block sleep until unlocked";
    exec = lib.getExe away;
    icon = "system-lock-screen";
    categories = [ "System" ];
  };

  # kded's "Trash Change Notifier" (trashdirnotify) watches every trash folder
  # KIO has made, including the .Trash-1000 on each NAS share a file was ever
  # deleted from (~/.config/trashrc [NetworkShares]). When such a share idles
  # out of its automount (x-systemd.idle-timeout=60, nixos/common/cifs.nix), the
  # module checks whether its trash folder still exists, and that check mounts
  # the share again - so every share it knows stays mounted, remounting each
  # minute. Unloading the module live stopped the remounts at once. Its loss is
  # small: KIO's trash announces its own changes, so only trash changes made by
  # non-KDE tools stop refreshing the Trash icon at once.
  # kded6 still reads kded5rc; the module stays off until it is loaded by name,
  # which nothing in KIO does.
  home.activation.disableTrashDirNotify = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    run ${lib.getExe' pkgs.kdePackages.kconfig "kwriteconfig6"} \
      --file kded5rc --group Module-trashdirnotify --key autoload false
  '';
}
