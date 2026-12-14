{
  description = "Emil's NixOS config";

  # No nixConfig: the binary caches live in nix.settings
  # (nixos/configuration.nix), where nobody has to accept them. A nixConfig
  # only reaches the daemon from a trusted user, and the setting that accepts
  # ours (accept-flake-config) accepts every other flake's too, including
  # daemon options such as post-build-hook, which run as root
  # (NixOS/nix#9649). The installer passes the caches with --option instead
  # (README, Fresh Installation).

  inputs = {
    # Nixpkgs (primary channel)
    nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";
    # Stable nixpkgs, exposed as pkgs.stable via the stable-packages overlay
    nixpkgs-stable.url = "github:nixos/nixpkgs/nixos-26.11";

    # Adds disko support for partitioning, formatting and LUKS on disks
    disko.url = "github:nix-community/disko";
    disko.inputs.nixpkgs.follows = "nixpkgs";

    # Home manager
    home-manager.url = "github:nix-community/home-manager/master";
    home-manager.inputs.nixpkgs.follows = "nixpkgs";

    # NixOS profiles to optimize settings for different hardware
    nixos-hardware.url = "github:NixOS/nixos-hardware/master";
    nixos-hardware.inputs.nixpkgs.follows = "nixpkgs";

    # VSCode extensions
    nix-vscode-extensions.url = "github:nix-community/nix-vscode-extensions";
    nix-vscode-extensions.inputs.nixpkgs.follows = "nixpkgs";

    # Secrets management
    sops-nix.url = "github:Mic92/sops-nix";
    sops-nix.inputs.nixpkgs.follows = "nixpkgs";

    # Pre-commit hooks (cachix/git-hooks.nix is the renamed pre-commit-hooks.nix)
    pre-commit-hooks.url = "github:cachix/git-hooks.nix";
    pre-commit-hooks.inputs.nixpkgs.follows = "nixpkgs";

    # Nixvim - Neovim configuration with Nix
    nixvim.url = "github:nix-community/nixvim";
    nixvim.inputs.nixpkgs.follows = "nixpkgs";

    # Catppuccin theming for NixOS and Home Manager
    catppuccin.url = "github:catppuccin/nix";
    catppuccin.inputs.nixpkgs.follows = "nixpkgs";

    # Plasma widget showing how long ago each NixOS channel last advanced
    nixos-channelstatus.url = "github:DocBrown101/org.kde.plasma.nixos.channelstatus";
    nixos-channelstatus.inputs.nixpkgs.follows = "nixpkgs";

    # AI coding agents (claude-code, opencode, gemini-cli, ...)
    # Keeps its own pinned nixpkgs on purpose so the numtide binary cache
    # applies - do NOT set inputs.nixpkgs.follows or the agents rebuild locally.
    llm-agents.url = "github:numtide/llm-agents.nix";
  };

  outputs =
    {
      self,
      nixpkgs,
      disko,
      nixos-hardware,
      sops-nix,
      pre-commit-hooks,
      ...
    }@inputs:
    let
      inherit (self) outputs;
      # Supported systems for your flake packages, shell, etc.
      # (linux only — the custom packages and NixOS config don't target darwin)
      systems = [
        "x86_64-linux"
        "aarch64-linux"
      ];
      # This is a function that generates an attribute by calling a function you
      # pass to it, with each system as an argument
      forAllSystems = nixpkgs.lib.genAttrs systems;
    in
    {
      # Your custom packages
      # Accessible through 'nix build', 'nix shell', etc
      packages = forAllSystems (
        system:
        let
          pkgs = import nixpkgs {
            inherit system;
            config.allowUnfree = true;
          };
        in
        # Only what builds on this system: vuescan is an x86_64 binary, and
        # exporting it for aarch64-linux anyway made `nix flake check
        # --all-systems` and `nix flake show` trip over it there.
        nixpkgs.lib.filterAttrs (_: nixpkgs.lib.meta.availableOn pkgs.stdenv.hostPlatform) (
          import ./pkgs pkgs
          // {
            # filebot can't live in ./pkgs (see there). `pkgs` is a plain nixpkgs
            # here, so `nix build .#filebot` is the way to test an update.sh bump.
            filebot = pkgs.callPackage ./pkgs/filebot { };
          }
        )
      );
      # Formatter for your nix files, available through 'nix fmt'
      # (nixfmt-tree = treefmt+nixfmt; plain nixfmt only reads stdin when nix
      # fmt invokes it without arguments, which breaks on Nix >= 2.25)
      formatter = forAllSystems (system: nixpkgs.legacyPackages.${system}.nixfmt-tree);

      # Your custom packages and modifications, exported as overlays
      overlays = import ./overlays { inherit inputs; };
      # Reusable nixos modules you might want to export
      # These are usually stuff you would upstream into nixpkgs
      nixosModules = import ./modules/nixos;
      # Reusable home-manager modules you might want to export
      # These are usually stuff you would upstream into home-manager
      # ('homeModules' is the standard output name; 'homeManagerModules' is
      # legacy and makes 'nix flake check' warn about an unknown output)
      homeModules = import ./modules/home-manager;

      # Development shells
      devShells = forAllSystems (system: {
        default = nixpkgs.legacyPackages.${system}.mkShell {
          inherit (self.checks.${system}.pre-commit-check) shellHook;
          buildInputs = self.checks.${system}.pre-commit-check.enabledPackages;

          packages = with nixpkgs.legacyPackages.${system}; [
            sops
            age
          ];
        };
      });

      # Flake checks for validation
      checks = forAllSystems (
        system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
        in
        {
          pre-commit-check = pre-commit-hooks.lib.${system}.run {
            src = ./.;
            hooks = {
              nixfmt.enable = true;
              statix.enable = true;
              deadnix.enable = true;
              # scripts/ is where the non-Nix logic lives, and shellcheck is the
              # only thing that reviews it. The scripts under pkgs/ are left to
              # writeShellApplication, which shellchecks them at build time —
              # they are fragments without a shebang, which this hook cannot read.
              shellcheck = {
                enable = true;
                files = "^scripts/.*\\.sh$";
              };
              check-added-large-files.enable = true;
              end-of-file-fixer.enable = true;
              trim-trailing-whitespace.enable = true;
              mixed-line-endings.enable = true;
              check-case-conflicts.enable = true;
              check-merge-conflicts.enable = true;
              detect-private-keys.enable = true;

              prettier = {
                enable = true;
                types_or = [
                  "yaml"
                  "markdown"
                ];
                excludes = [ "^secrets/.*" ];
              };

              # Every value outside the sops metadata has to be a whole
              # ENC[AES256_GCM,data:...,iv:...,tag:...,type:...] string, and the
              # metadata has to carry its encrypted mac. Grepping for "sops:"
              # passed a file whose values had been put back in plaintext under
              # its metadata block, or one that only mentioned "sops:" in a
              # comment. Leaves are every path that is not an object or array:
              # jq's paths(scalars) skips false and null, since a filter that
              # yields false or null does not select. Checks the files
              # pre-commit hands it (nested ones included), not a glob of its own.
              sops-encrypted = {
                enable = true;
                name = "sops-encrypted";
                entry = "${pkgs.writeShellScript "check-sops" ''
                  # Without pipefail a file yq cannot parse got past: jq read
                  # empty input, printed nothing and exited 0, which reads as
                  # "every value encrypted".
                  set -o pipefail
                  status=0
                  for file in "$@"; do
                    if ! plain="$(${pkgs.yq-go}/bin/yq -o=json '.' "$file" | ${pkgs.jq}/bin/jq -r '
                        def enc: type == "string" and test("^ENC\\[AES256_GCM,data:[A-Za-z0-9+/=]*,iv:[A-Za-z0-9+/=]+,tag:[A-Za-z0-9+/=]+,type:[a-z]+\\]$");
                        if type != "object" or ((.sops | type) != "object") or ((.sops.mac | enc) | not)
                        then "(no sops metadata)"
                        else del(.sops) | paths(type != "object" and type != "array") as $p | getpath($p)
                          | select(enc | not)
                          | $p | map(tostring) | join(".") end')"; then
                      echo "ERROR: $file could not be read as YAML"
                      status=1
                    elif [[ -n "$plain" ]]; then
                      echo "ERROR: $file has values sops has not encrypted:"
                      sed 's/^/  /' <<<"$plain"
                      status=1
                    fi
                  done
                  exit "$status"
                ''}";
                files = "^secrets/.*\\.yaml$";
              };
            };
          };
        }
      );

      # NixOS configuration entrypoint
      # Available through 'nixos-rebuild --flake .#your-hostname'
      nixosConfigurations = {
        fw13 = nixpkgs.lib.nixosSystem {
          specialArgs = { inherit inputs outputs; };
          modules = [
            # > Our main nixos configuration file <
            ./nixos/configuration.nix
            disko.nixosModules.disko
            nixos-hardware.nixosModules.framework-13-7040-amd
            sops-nix.nixosModules.sops
            inputs.catppuccin.nixosModules.catppuccin
          ];
        };
      };
    };
}
