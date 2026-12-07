{ pkgs, lib, ... }:

let
  # Puts a backup host's B2 bucket back to how it was before an attack (see nixos/backups.nix)
  restic-b2-rollback = pkgs.writers.writePython3Bin "restic-b2-rollback" {
    libraries = [ pkgs.python3Packages.boto3 ];
    flakeIgnore = [ "E501" ];
  } (builtins.readFile ../scripts/restic-b2-rollback.py);
in
{
  home.packages = with pkgs; [
    restic-b2-rollback
    (callPackage ../pkgs/actual-desktop.nix { })
    bitwarden-desktop
    chromium
    (pkgs.feishin.overrideAttrs (oldAttrs: {
      nativeBuildInputs = (oldAttrs.nativeBuildInputs or [ ]) ++ [ pkgs.makeWrapper ];
      postFixup = (oldAttrs.postFixup or "") + ''
        wrapProgram $out/bin/feishin --add-flags "--ozone-platform=x11"
      '';
    }))
    heynote
    kdePackages.kasts
    micro
    obsidian
    #onlyoffice-desktopeditors
    tutanota-desktop
    vlc
  ];

  # Claude Desktop (installed in nixos/workstation.nix) reads extra Electron flags from here.
  # Same colour fix as VS Code: stay on Wayland but skip Chromium's colour management.
  xdg.configFile."claude-desktop-flags.conf".text = ''
    --disable-features=WaylandWpColorManagerV1
  '';

  # Tuta's "integrate into desktop" writes its own launcher in ~/.local/share/applications that
  # runs the raw AppImage binary, which can't start outside the Nix wrapper ("won't launch"),
  # and hides the Nix launcher. Listing that binary in Tuta's own opt-out file stops the prompt;
  # the activation below clears any launcher and icons it already wrote.
  xdg.configFile."tuta_integration/no_integration".text =
    let
      tuta = pkgs.tutanota-desktop;
      extracted = pkgs.appimageTools.extract { inherit (tuta) pname version src; };
    in
    "${extracted}/tutanota-desktop\n";

  home.activation.removeTutaSelfIntegration = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    for f in "$HOME/.local/share/applications/tutanota-desktop.desktop" \
             "$HOME/.local/share/icons/hicolor/64x64/apps/tutanota-desktop.png" \
             "$HOME/.local/share/icons/hicolor/512x512/apps/tutanota-desktop.png"; do
      if [ -f "$f" ] && [ ! -L "$f" ]; then
        run rm -f $VERBOSE_ARG "$f"
      fi
    done
  '';
}
