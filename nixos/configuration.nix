# This is your system's configuration file.
# Use this to configure your system environment (it replaces /etc/nixos/configuration.nix)
{
  inputs,
  outputs,
  lib,
  config,
  pkgs,
  ...
}:
{
  # You can import other NixOS modules here
  imports = [
    # Modules this flake exports (from modules/nixos) would go here:
    # outputs.nixosModules.example

    # Home Manager as a NixOS module (hardware/disko/sops/catppuccin modules
    # are wired up in flake.nix next to the host definition)
    inputs.home-manager.nixosModules.home-manager

    ./hardware-configuration.nix
    ./disks.nix
    ./common/pipewire.nix
    ./kde.nix
    ./common/steam.nix
    ./common/yubikey.nix
    ./common/sops.nix
    ./common/cifs.nix
    ./common/catppuccin.nix
  ];

  home-manager = {
    # Reuse the system nixpkgs instance (with the overlays/config below) instead
    # of evaluating a second private instance — faster rebuilds, and one single
    # place (this file) for overlays and allowUnfree.
    useGlobalPkgs = true;
    # Install home.packages via users.users.emil.packages (/etc/profiles,
    # part of the system closure) instead of the nix-env profile at
    # ~/.nix-profile, whose GC root nh clean 4.4.0 deletes (nh issue #722).
    useUserPackages = true;
    # If HM starts managing a file that already exists on disk, rename the old
    # file to *.backup instead of aborting the whole system switch.
    backupFileExtension = "backup";
    extraSpecialArgs = { inherit inputs outputs; };
    users = {
      emil = import ../home-manager/home.nix;
    };
  };

  nixpkgs = {
    # You can add overlays here
    overlays = [
      # Add overlays your own flake exports (from overlays and pkgs dir):
      outputs.overlays.additions
      outputs.overlays.modifications
      outputs.overlays.stable-packages

      # You can also add overlays exported from other flakes:
      # neovim-nightly-overlay.overlays.default

      # VSCode marketplace extensions -> pkgs.vscode-marketplace.*
      inputs.nix-vscode-extensions.overlays.default

      # The AI coding agents are intentionally NOT an overlay: per upstream's
      # README they are referenced directly from inputs.llm-agents.packages
      # (home.nix, vscode.nix), built against the flake's own pinned nixpkgs
      # so the numtide binary cache applies. Its overlays.shared-nixpkgs would
      # rebuild them against our nixpkgs and miss the cache.
    ];
    # Configure your nixpkgs instance
    config = {
      allowUnfree = true;
    };
  };

  # Nix settings
  nix = {
    # Flake-only system: disable the nix-channel machinery. <nixpkgs> and the
    # system flake registry still resolve to this flake's pinned input via the
    # nixpkgs.flake.setNixPath/setFlakeRegistry defaults.
    channel.enable = false;
    # Registry to make nix3 commands consistent with your flake
    registry = lib.mapAttrs (_: flake: { inherit flake; }) inputs;
    # Deduplicate the store on a schedule (idle priority, AC only, catches up
    # on missed runs) instead of hardlinking during every build —
    # auto-optimise-store slows builds (NixOS/nix#6033).
    optimise = {
      automatic = true;
      dates = [ "weekly" ];
    };
    settings = {
      experimental-features = [
        "nix-command"
        "flakes"
      ];
      # Disable 'warning : git tree 'nix-config folder' is dirty'
      warn-dirty = false;
      # emil is deliberately NOT a trusted user, and accept-flake-config stays
      # off. A trusted user is root in all but name: it can hand the root
      # daemon a post-build-hook, a substituter that runs a program, or
      # unsigned store paths. With accept-flake-config on as well, any flake
      # emil ran (`nix run github:...`, `nix develop` in a fresh clone, an AI
      # agent's build) could do the same through its nixConfig
      # (NixOS/nix#9649, open since 2023). Nothing here needs either: the
      # caches below are system-wide, and sudo is still there for root.
      # The extra binary caches. System-wide, so every build uses them
      # without any flake's nixConfig being involved.
      extra-substituters = [
        "https://nix-community.cachix.org"
        "https://cache.numtide.com"
      ];
      extra-trusted-public-keys = [
        "nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs="
        "niks3.numtide.com-1:DTx8wZduET09hRmMtKdQDxNNthLQETkc/yaX7M4qK0g="
      ];
    };
  };

  # Sets Host Name for the device
  networking.hostName = "fw13";

  # Bootloader
  boot = {
    loader = {
      timeout = 0;
      systemd-boot = {
        enable = true;
        memtest86.enable = true;
        # nixpkgs defaults this to true, which lets anyone at the keyboard edit
        # the kernel command line at boot (init=/bin/sh, then the passphrase
        # gives a root shell with no login). The menu is hidden (timeout 0) and
        # nothing here needs boot-time edits; an older generation is still one
        # Space key-press away.
        editor = false;
        # Cap stored generations so the 2G ESP doesn't fill up with old kernels/initrds
        configurationLimit = 10;
      };
      efi.canTouchEfiVariables = true;
    };
    initrd = {
      # Don't echo asterisks while typing the LUKS passphrase at boot
      # (password-echo: "yes" = show chars, "masked" = asterisks (default), "no" = nothing)
      luks.devices."crypted".crypttabExtraOpts = [ "password-echo=no" ];
    };
    # Graphical boot splash + LUKS password screen (themed via ./common/catppuccin.nix)
    plymouth.enable = true;
    consoleLogLevel = 0;
    kernelParams = [
      "quiet"
      "rd.udev.log_level=3"
      "rd.systemd.show_status=auto"
    ];
    # Enable tmpfs for /tmp
    tmp = {
      useTmpfs = true;
      tmpfsSize = "16G"; # Adjust size as needed
    };
    # Enable latest linux kernel
    kernelPackages = pkgs.linuxPackages_latest;
  };

  # Compressed RAM-backed swap (no disk partition required).
  zramSwap.enable = true;

  # Enables automatic upgrades
  #system.autoUpgrade.enable = true;
  #system.autoUpgrade.allowReboot = true;

  # NixOS simple statefull firewall blocks incoming connections and other unexpected packets. It's enabled by default.
  #networking.firewall.enable = false;

  # Enable networking
  networking.networkmanager.enable = true;
  # A switch stops a changed unit before activating and starts it again after,
  # unless told otherwise. For NetworkManager that takes the network down while
  # systemd re-executes, and on 2026-11-09 a NAS share that was mounted at the
  # time (/mnt/backups, its server now unreachable) stalled systemd's generator
  # run for 90s until PID 1 gave up with "Freezing execution": no unit could be
  # started again, so NetworkManager never came back and only a hard reboot
  # helped. Restarted in the new configuration instead, it stays up through the
  # re-exec, as it did through the 2026-11-07 switch that also re-executed
  # systemd with a share mounted. (wpa_supplicant is not stopped by a switch.)
  systemd.services.NetworkManager.stopIfChanged = false;

  # Enable Bluetooth
  hardware = {
    bluetooth = {
      enable = true;
      powerOnBoot = true;
    };
    # Enables RTL-SDR udev rules etc.
    rtl-sdr.enable = true;
  };

  # Services
  services = {
    # VueScan ships udev rules giving the user access to the USB scanners it
    # drives. It is installed through home.packages, and rules in a user
    # profile reach no udev at all, so they are registered here.
    udev.packages = [ pkgs.vuescan ];
    # Periodic TRIM for the SSD (LUKS allowDiscards is set in disks.nix)
    fstrim.enable = true;
    # Enables firmware updates
    fwupd = {
      enable = true;
      # No lvfs-testing: Framework publishes its 7040 releases to the stable
      # LVFS remote, and testing only adds the betas, some of which Framework
      # has held back and which may not be downgradable.
    };
    # Enable fingerprint sensor
    fprintd.enable = true;
    # Keyboard layout. Plasma runs on Wayland (SDDM Wayland), so the full X
    # server isn't enabled; xkb here still feeds SDDM and the Plasma default.
    xserver.xkb = {
      layout = "dk";
      # nodeadkeys: ~ ` ^ ´ emit literally instead of acting as dead keys
      # (composing accents). Ghostty swallows dead-key sequences, so a bare
      # layout makes ~ untypable in the terminal.
      variant = "nodeadkeys";
    };
  };

  # Programs
  programs = {
    # Enables KDE Connect
    kdeconnect.enable = true;
    # Enable zsh
    zsh.enable = true;
    # Enable nh and let it handle store cleanup (store-aware GC).
    nh = {
      enable = true;
      # Sets the NH_FLAKE environment variable for all sessions.
      flake = "/home/emil/Documents/nix-conf";
      clean = {
        enable = true;
        extraArgs = "--keep-since 30d --keep 10";
      };
    };
  };

  # Framework 13 fan control
  hardware.fw-fanctrl.enable = true;

  # Packages to be installed systemwide
  #environment.systemPackages = with pkgs; [
  #];

  # Set your time zone
  time.timeZone = "Europe/Copenhagen";

  # Select internationalisation properties
  i18n.defaultLocale = "en_DK.UTF-8";

  i18n.extraLocaleSettings = {
    LC_ADDRESS = "da_DK.UTF-8";
    LC_IDENTIFICATION = "da_DK.UTF-8";
    LC_MEASUREMENT = "da_DK.UTF-8";
    LC_MONETARY = "da_DK.UTF-8";
    LC_NAME = "da_DK.UTF-8";
    LC_NUMERIC = "da_DK.UTF-8";
    LC_PAPER = "da_DK.UTF-8";
    LC_TELEPHONE = "da_DK.UTF-8";
    LC_TIME = "da_DK.UTF-8";
  };

  # Configure console keymap
  console.keyMap = "dk-latin1";

  # Defines users, groups etc.
  users.users = {
    emil = {
      isNormalUser = true;
      # What NixOS allocates the first normal user anyway; pinned because
      # scripts/pre-install-secrets.sh chowns the age key to it before the
      # user exists.
      uid = 1000;
      description = "Emil Lassen";
      # Password hash managed by sops-nix
      hashedPasswordFile = config.sops.secrets.emil_password_hash.path;
      extraGroups = [
        "networkmanager"
        "wheel"
        "dialout"
        "plugdev"
      ];
      shell = pkgs.zsh;
    };
  };

  # Generation cleanup is handled by programs.nh.clean (see above).

  # https://wiki.nixos.org/wiki/FAQ/When_do_I_update_stateVersion
  system.stateVersion = "26.05";
}
