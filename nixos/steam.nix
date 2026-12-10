# Enable Steam and open remote play ports

{ lib, pkgs, ... }:

{
  programs.steam = {
    enable = true;
    remotePlay.openFirewall = lib.mkDefault true; # Open ports in the firewall for Steam Remote Play

    # GE-Proton from nixpkgs, the same build battlenet-umu runs its prefix with, so a
    # non-Steam shortcut to Battle.net can use that prefix through Steam's own Proton.
    # (battle-net-umu itself can't start from Steam: umu's FHS sandbox fails to nest
    # inside Steam's.)
    extraCompatPackages = [ pkgs.proton-ge-bin ];
  };
}
