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
    (callPackage ../pkgs/conduit-desktop.nix { })
    # X11 keeps the colours right: on Wayland, Chromium's colour management lifts the dark
    # ones. VS Code's --disable-features fix doesn't work here, because the app sets its own
    # disable-features at startup, which replaces ours.
    (pkgs.symlinkJoin {
      name = "feishin";
      paths = [ pkgs.feishin ];
      nativeBuildInputs = [ pkgs.makeWrapper ];
      postBuild = ''
        wrapProgram $out/bin/feishin --add-flags "--ozone-platform=x11"
      '';
    })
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
  # and hides the Nix launcher. Listing that binary in Tuta's own opt-out file stops the prompt.
  # The file must be a plain writable file: Tuta only counts it if it can write to it, so a
  # home-manager symlink into the read-only store makes it ask again and crash on saving.
  # The activation also clears any launcher and icons Tuta already wrote.
  #
  # Since nixpkgs 2026-12-26 the package sets APPIMAGE=tutanota-desktop, so Tuta writes that
  # stable name into the opt-out file itself, and its src is already the extracted AppImage
  # (extracting it again broke the Dec 27 fleet-update). Its passthru.sources marks the new
  # package; the older one needs the extracted binary's store path.
  home.activation.tutaNoIntegration =
    let
      tuta = pkgs.tutanota-desktop;
      binary =
        if tuta ? sources then
          "tutanota-desktop"
        else
          "${pkgs.appimageTools.extract { inherit (tuta) pname version src; }}/tutanota-desktop";
    in
    lib.hm.dag.entryAfter [ "writeBoundary" ] ''
      optout="''${XDG_CONFIG_HOME:-$HOME/.config}/tuta_integration/no_integration"
      if [ -L "$optout" ]; then
        run rm -f $VERBOSE_ARG "$optout"
      fi
      run mkdir -p "$(dirname "$optout")"
      if ! grep -qxF ${lib.escapeShellArg binary} "$optout" 2>/dev/null; then
        run sh -c 'echo "$1" >> "$2"' _ ${lib.escapeShellArg binary} "$optout"
      fi

      for f in "$HOME/.local/share/applications/tutanota-desktop.desktop" \
               "$HOME/.local/share/icons/hicolor/64x64/apps/tutanota-desktop.png" \
               "$HOME/.local/share/icons/hicolor/512x512/apps/tutanota-desktop.png"; do
        if [ -f "$f" ] && [ ! -L "$f" ]; then
          run rm -f $VERBOSE_ARG "$f"
        fi
      done
    '';
}
