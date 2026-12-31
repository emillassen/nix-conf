# This is your home-manager configuration file
# Use this to configure your home environment (it replaces ~/.config/nixpkgs/home.nix)
{
  inputs,
  lib,
  pkgs,
  ...
}:
{
  # You can import other home-manager modules here
  imports = [
    # Modules this flake exports (from modules/home-manager) would go here:
    # outputs.homeModules.example

    # Modules exported from other flakes:
    inputs.catppuccin.homeModules.catppuccin

    # Per-app configs:
    ./config/git.nix
    ./config/catppuccin.nix
    ./config/ghostty.nix
    ./config/nixvim.nix
    ./config/zsh/zsh.nix
    ./config/vscode.nix
    ./config/helix.nix
    ./config/games.nix
    ./config/misterzine.nix
    ./config/kde.nix
  ];

  # Overlays and nixpkgs config (allowUnfree etc.) come from the system-level
  # nixpkgs instance — home-manager.useGlobalPkgs is enabled in
  # nixos/configuration.nix, so nixpkgs.* options must not be set here.

  home = {
    username = "emil";
    homeDirectory = "/home/emil";
    sessionVariables = {
      VISUAL = "nvim";
      EDITOR = "nvim";
      # NH_FLAKE is set system-wide via programs.nh.flake (nixos/configuration.nix)
    };
    enableNixpkgsReleaseCheck = false;
  };

  # Whether mupdf builds again cannot be seen from evaluation, only that it or
  # kcc changed since stable.kcc (below) was put in. If the build still fails,
  # update the versions and patch count here.
  warnings =
    lib.optional
      (
        pkgs.kcc.version != "9.6.2"
        || pkgs.mupdf.version != "1.28.5"
        || builtins.length pkgs.mupdf.patches != 3
      )
      ''
        kcc or mupdf changed in nixpkgs, so stable.kcc in home-manager/home.nix may no longer be needed. Try:
          nix build --no-link .#nixosConfigurations.fw13.pkgs.kcc
      '';

  home.packages =
    with pkgs;
    [
      amdgpu_top # AMD GPU monitoring tool
      android-tools # Android SDK tools (adb, fastboot, etc.)
      ansible # IT automation and configuration management
      anydesk # Remote desktop application
      #bambu-studio # PC Software for BambuLab's 3D printers
      # bat, btop and lazygit are configured as programs in config/catppuccin.nix
      # so Catppuccin can theme them.
      blender # 3D modelling suite
      bottom # System monitor (btm command)
      blisp # In-System-Programming (ISP) tool & library
      calibre # E-book management application
      chirp # Radio programming software
      chromium # Open-source web browser
      curl # Command-line tool for transferring data
      delfin # Jellyfin client
      discord # Voice and text chat application
      drtv-dl # Download DRTV series for Jellyfin via yt-dlp (from /nix-conf/pkgs)
      duf # Disk usage analyzer
      easyeffects # Audio effects for PipeWire
      fastfetch # System information tool
      # FreeCAD from the stable channel: same 1.1.4 today, but prebuilt in the
      # 26.11 cache — on fresh unstable revs its vtk/pdal dependency chain is
      # often not cached yet and takes hours to compile locally.
      stable.freecad # Opensource CAD
      feishin # Full-featured Jellyfin, Navidrome, and OpenSubsonic Compatible Music Player
      ffmpeg # Multimedia framework for video/audio processing
      filebot # TV show and movie file renaming tool
      firefox # Web browser
      #gimp # Image editing software (disabled)
      internetarchive # Python and Command-Line Interface to Archive.org
      inkscape # Vector graphics editor
      iperf # Network performance testing tool
      iw # Wireless configuration utility
      # kcc from the stable channel: same 9.6.2, but unstable's pulls in a mupdf
      # 1.28.5 whose C++ binding generator fails with libclang 23 (the default
      # since December 2026). Back to plain kcc once that builds on unstable
      # again; `warnings` below says when it is worth a try.
      stable.kcc # Kindle Comic Converter
      krita # Digital painting application
      #lgogdownloader # GOG.com game downloader
      libation
      libreoffice # Office suite
      mediainfo-gui # Media file information viewer
      meshcore-cli # CLI companion for MeshCore mesh radio devices
      mkvtoolnix # Matroska video tools
      mpv # Media player
      proton-vpn # Official Proton VPN client
      ncdu # Disk usage analyzer with ncurses interface
      nerd-fonts.hack # Hack font with programming symbols
      nextcloud-client # Nextcloud desktop sync client
      nix-prefetch # Prefetch any fetcher function call, e.g. a package source
      nvme-cli # NVM-Express user space tooling for Linux
      orca-slicer # G-code generator for 3D printers.
      # Icon theme (Papirus-Dark is the active one). A hand-installed copy
      # under ~/.local/share/icons would shadow it.
      papirus-icon-theme
      pciutils # PCI utilities (lspci, etc.)
      # The git hooks `nix develop` installs call prek by a store path nothing
      # keeps alive, so the first garbage collection after it broke every
      # commit and push ("exec: prek: not found"). They fall back to prek on
      # PATH, and this is that fallback.
      prek
      pupdate # Pupdate tool
      # uv's own downloaded CPython is a generic-linux build that NixOS cannot
      # exec (stub-ld). uvx runs with --python-preference system, so a real
      # interpreter on PATH keeps it from reaching for the broken one.
      python3 # Python interpreter (used by uvx-launched MCP servers)
      remmina # Remote desktop client
      s-tui # Stress testing and monitoring tool
      sdrpp # Software-defined radio application
      signal-desktop # Signal messenger desktop client
      spotify # Music streaming service
      standardebooks-dl # Sync a Calibre-style library with standardebooks.org (from /nix-conf/pkgs)
      stress-ng # System stress testing tool
      thunderbird # Full-featured e-mail client
      usbutils # USB utilities (lsusb, etc.)
      uv # Python package/project manager (provides uvx, used to launch MCP servers)
      vuescan # Scanner software (from /nix-conf/pkgs)
      wavemon # Wireless network monitoring tool
      wget # File downloader
      wireguard-tools # WireGuard VPN tools
      wirelesstools # Wireless networking tools
      wl-clipboard # Wayland clipboard utilities
      yacreader # Comic book reader
      yt-dlp # YouTube video downloader
    ]
    # AI coding agents, referenced directly from the flake's packages output as
    # upstream's README documents (built against its own pinned nixpkgs, so the
    # numtide binary cache applies). claude-code and codex are declared in config/vscode.nix.
    ++ (with inputs.llm-agents.packages.${pkgs.stdenv.hostPlatform.system}; [
      opencode # Open source coding agent
      gemini-cli # Google Gemini CLI agent
    ])
    # NixOS Channel-Status panel widget. Plasma finds it through XDG_DATA_DIRS
    # (/etc/profiles/per-user/emil/share); a copy under ~/.local/share/plasma
    # would shadow it.
    ++ [ inputs.nixos-channelstatus.packages.${pkgs.stdenv.hostPlatform.system}.default ];

  # Required to autoload fonts from packages installed via Home Manager
  fonts.fontconfig.enable = true;

  # https://wiki.nixos.org/wiki/FAQ/When_do_I_update_stateVersion
  home.stateVersion = "26.05";
}
