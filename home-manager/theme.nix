{ lib, options, ... }:

{
  catppuccin = {
    flavor = "mocha";
    accent = "teal";
    enable = true;
    autoEnable = true; # Silences enrollment warnings
    cursors.enable = false; # Let Stylix handle cursors to avoid conflicts
    vscode.profiles.default.enable = true;
  };

  # Silence Hyprland config warning (triggered by catppuccin module evaluation)
  wayland.windowManager.hyprland.configType = "hyprlang";

  stylix.targets = lib.mkMerge [
    {
      vscode.enable = false;

      # Stylix only auto-enables its Qt target when Home Manager runs as a NixOS module.
      # It would pick a different Qt style than catppuccin's Kvantum theme and trip
      # catppuccin's assertion, so leave Qt to catppuccin/the desktop as before.
      qt.enable = false;

      # Rofi isn't used, and Stylix's rofi target still sets the renamed programs.rofi.font
      rofi.enable = false;
    }

    # Home Manager removed programs.wayprompt (nixpkgs dropped the package), but older
    # Stylix's wayprompt target still sets it, which fails an assertion (nix-community/stylix#2556).
    # Stylix removed the target on 2026-11-22 (mkRemovedOptionModule, which hides the option and
    # fails if it's set), so only set it while the option is still a real one.
    # Drop this block once the lock has Stylix ≥ 2026-11-22 everywhere.
    (lib.optionalAttrs ((options.stylix.targets.wayprompt.enable.visible or true) != false) {
      wayprompt.enable = false;
    })
  ];
}
