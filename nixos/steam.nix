# Enable Steam and open remote play ports

{ lib, pkgs, ... }:

{
  programs.steam = {
    enable = true;
    remotePlay.openFirewall = lib.mkDefault true; # Open ports in the firewall for Steam Remote Play

    # GE-Proton for non-Steam shortcuts such as Battle.net (WoW Forever), the same
    # setup as on the Steam Deck: add the launcher as a non-Steam game, pick GE-Proton,
    # and use Steam Input's Gamepad layout.
    extraCompatPackages = [ pkgs.proton-ge-bin ];
  };
}
