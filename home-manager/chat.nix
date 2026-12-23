{ pkgs, ... }:

{
  home.packages = with pkgs; [
    discord
    # X11 keeps the colours right: on Wayland, Chromium's colour management lifts the dark
    # ones. VS Code's --disable-features fix doesn't work here, because the app sets its own
    # disable-features at startup, which replaces ours.
    (element-desktop.override {
      commandLineArgs = "--ozone-platform=x11";
    })
    mumble
    telegram-desktop
    zulip
  ];

  # Element Desktop reads this on start (it ships its own Element Web build, so the
  # server's config.json doesn't apply). Calls go through Element Call only.
  xdg.configFile."Element/config.json".text = builtins.toJSON {
    show_labs_settings = true;
    element_call.use_exclusively = true;
    setting_defaults.custom_themes = [
      {
        name = "Example theme";
        colors.primary-color = "#9F8652";
      }
      {
        name = "Another theme";
        colors.primary-color = "#526A9E";
      }
      {
        name = "Catppuccin Mocha";
        is_dark = true;
        colors = {
          accent-color = "#b4befe";
          primary-color = "#b4befe";
          warning-color = "#f38ba8";
          alert = "#e5c890";
          sidebar-color = "#11111b";
          roomlist-background-color = "#181825";
          roomlist-text-color = "#cdd6f4";
          roomlist-text-secondary-color = "#313234";
          roomlist-highlights-color = "#45475a";
          roomlist-separator-color = "#7f849c";
          timeline-background-color = "#1e1e2e";
          timeline-text-color = "#cdd6f4";
          secondary-content = "#cdd6f4";
          tertiary-content = "#cdd6f4";
          timeline-text-secondary-color = "#a6adc8";
          timeline-highlights-color = "#181825";
          reaction-row-button-selected-bg-color = "#585b70";
          menu-selected-color = "#45475a";
          focus-bg-color = "#585b70";
          room-highlight-color = "#89dceb";
          togglesw-off-color = "#9399b2";
          other-user-pill-bg-color = "#89dceb";
          username-colors = [
            "#cba6f7"
            "#eba0ac"
            "#fab387"
            "#a6e3a1"
            "#94e2d5"
            "#89dceb"
            "#74c7ec"
            "#b4befe"
          ];
          avatar-background-colors = [
            "#89b4fa"
            "#cba6f7"
            "#a6e3a1"
          ];
        };
      }
    ];
  };
}
