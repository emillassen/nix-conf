_: {
  # scdaemon's built-in CCID driver cannot open the YubiKey while pcscd
  # (started by programs.yubikey-manager, which ykman uses) holds the reader:
  # gpg --card-status then fails with "No such device", and so does signing.
  # disable-ccid makes scdaemon go through pcscd like everything else.
  home.file.".gnupg/scdaemon.conf".text = ''
    disable-ccid
  '';

  programs = {
    git = {
      enable = true;

      # GPG signing
      signing = {
        key = "0F3E92F0DA4F2DD1";
        signByDefault = true;
      };

      settings = {
        user = {
          name = "Emil Lassen";
          email = "emil@emillassen.com";
        };

        # Modern Git defaults and other settings
        init.defaultBranch = "main";
        push.autoSetupRemote = true;
        pull.rebase = true;
        merge.conflictstyle = "zdiff3";
        diff.colorMoved = "default";

        # Useful aliases
        alias = {
          st = "status";
          co = "checkout";
          cb = "checkout -b";
          br = "branch";
          lg = "log --graph --pretty=format:'%Cred%h%Creset -%C(yellow)%d%Creset %s %Cgreen(%cr) %C(bold blue)<%an>%Creset' --abbrev-commit";
          unstage = "restore --staged";
        };
      };
    };

    delta = {
      enable = true;
      enableGitIntegration = true;
      options = {
        side-by-side = true;
        # syntax-theme is set by Catppuccin (config/catppuccin.nix)
      };
    };

    gh = {
      enable = true;
      settings = {
        version = "1";
        git_protocol = "ssh";
        prompt = "enabled";
      };
    };
  };
}
