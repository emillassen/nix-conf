# System-wide Catppuccin theming via the catppuccin/nix flake.
# https://nix.catppuccin.com
{
  catppuccin = {
    # Global flavor used by every catppuccin target on this host.
    flavor = "mocha";
    enable = true;
    # Enroll system targets explicitly (tty + plymouth below) rather than everything.
    autoEnable = false;

    # Virtual console / TTY colors.
    tty.enable = true;

    # Boot splash / LUKS password screen (boot.plymouth enabled in ../configuration.nix).
    # Uses the global flavor (mocha) above; this target has no accent option.
    plymouth.enable = true;
  };
}
