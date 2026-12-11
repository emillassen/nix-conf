# MisterZine Jellyfin on the MiSTer Pi. misterzine-jellyfin-update (pkgs/)
# builds a release from public source and installs it over SSH. It is run by
# hand: an hourly timer used to do it, and that meant code from the newest
# upstream tag ran unattended as emil every hour. Key login to the MiSTer is
# set up once with `misterzine-jellyfin-update --setup-ssh` (asks the MiSTer's
# root password), and again after a MiSTer Linux update, which drops the key.
{ lib, pkgs, ... }:
{
  home.packages = lib.mkAfter [ pkgs.misterzine-jellyfin-update ];
  home.sessionVariables.MISTERZINE_HOST = "192.168.1.80";
}
