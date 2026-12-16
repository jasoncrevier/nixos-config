# Bitwig Studio beta: the nixpkgs package with a newer installer swapped in.
# Everything else (dependencies, wrapper, meta) follows nixpkgs on each flake.lock update.
# When nixpkgs ships this version as stable, drop this file and use pkgs.bitwig-studio6.
{
  bitwig-studio6,
  fetchurl,
  graphene,
  gtk4,
}:

bitwig-studio6.overrideAttrs (
  finalAttrs: old: {
    version = "6.2-beta.2";

    src = fetchurl {
      name = "bitwig-studio-${finalAttrs.version}.deb";
      # The URL spells the version Bitwig's way: "6.2%20Beta%202".
      url = "https://www.bitwig.com/dl/Bitwig%20Studio/6.2%20Beta%202/installer_linux";
      hash = "sha256-IEqVqUteqFNQ2swbsMbTHEi/MK42lapkDfSDXW3Xpoo=";
    };

    # 6.2 links against GTK 4; nixpkgs (still on 6.1) doesn't list these yet.
    buildInputs = old.buildInputs ++ [
      graphene
      gtk4
    ];
  }
)
