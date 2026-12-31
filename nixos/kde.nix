_: {
  # Enable the KDE Plasma Desktop Environment.
  services = {
    displayManager = {
      # KDE's own successor to SDDM. It has no themes: the login screen takes
      # its colours from a copy of emil's Plasma settings, made by hand in
      # System Settings (README, Post-Install Configuration).
      plasma-login-manager.enable = true;
      defaultSession = "plasma";
      autoLogin = {
        enable = true;
        user = "emil";
      };
    };
    desktopManager.plasma6.enable = true;
  };
}
