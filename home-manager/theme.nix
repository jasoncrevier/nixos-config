{ ... }:

{
  catppuccin = {
    flavor = "mocha";
    accent = "teal";
    enable = true;
    autoEnable = true; # Silences enrollment warnings
    cursors.enable = false; # Let Stylix handle cursors to avoid conflicts
    vscode.profiles.default.enable = true;
  };

  stylix.targets = {
    vscode.enable = false;

    # Stylix only auto-enables its Qt target when Home Manager runs as a NixOS module.
    # It would pick a different Qt style than catppuccin's Kvantum theme and trip
    # catppuccin's assertion, so leave Qt to catppuccin/the desktop as before.
    qt.enable = false;

    # River isn't used, and Stylix's river target still sets the renamed
    # wayland.windowManager.river.settings (an evaluation warning on every host)
    river.enable = false;
  };
}
