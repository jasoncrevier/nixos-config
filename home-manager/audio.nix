{ pkgs, inputs, ... }:

let
  koala = pkgs.callPackage ../pkgs/koala-sampler.nix { };
in
{
  imports = [ ./yabridge.nix ];

  home.packages = with pkgs; [
    (callPackage ../pkgs/amplitude/default.nix { })
    (callPackage ../pkgs/bitwig-studio6.nix { })
    (callPackage ../pkgs/graillon-free.nix { }) # pitch correction / autotune
    koala
    (callPackage ../pkgs/native-plugins.nix { src = inputs.linux-plugins; })
    cardinal
    mixxx
    qpwgraph
    reaper
    sfizz
    vital
  ];
  # Plugins in home.packages need no links: NixOS puts the profile's lib/{vst,vst3,clap,lv2}
  # on VST_PATH, VST3_PATH, CLAP_PATH and LV2_PATH, which Bitwig reads.
  # Reaper ignores those, so add the /etc/profiles/per-user/jason/lib/* folders in its preferences.

  # Koala only reads its packs from ~/.local/share/Koala/packs, so link the bundled Basics pack there.
  # Its CLAP/VST3 plugins need no links: they come through CLAP_PATH/VST3_PATH like the rest.
  xdg.dataFile."Koala/packs/Basics-17.kpk".source =
    "${koala}/share/koala-sampler/packs/Basics-17.kpk";
}
