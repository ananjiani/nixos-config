# Steam Deck — Home Manager configuration
#
# Minimal user config. Save sync (Syncthing, Ludusavi) and MangoHUD come from
# the dendritic gaming module. `desktop = false` drops its launcher extras
# (Hydra, Heroic, Lutris, UMU, protontricks, winetricks, Vesktop), because
# Jovian already provides Steam, gamescope, the controller stack and MangoHUD.
{
  ...
}:

{
  imports = [
    ../_profiles/essentials/home.nix
  ];

  # ── Gaming user-level tools ────────────────────────────────────────
  gaming = {
    enable = true;
    # Jovian already provides Steam, gamescope, controller udev rules and
    # MangoHUD. This drops Hydra and the other desktop launcher extras.
    desktop = false;
    syncthing = {
      enable = true;
      device = "steamdeck";
    };
    ludusavi.backupPath = "/home/ammar/Games/Saves/steamdeck";
    wowForever = {
      enable = true;
      mullvadExclude = false; # no Mullvad on the Deck
      # ConsolePort stays in; it replaces Bartender's bars.
      excludeAddons = [ "wow-bartender4" ];
      # Controller keybinds and the addon on/off lists are the Deck's own. cache.md5
      # describes the keybind files, so it has to stay with them.
      localWtfFiles = [
        "Account/**/bindings-cache.*"
        "Account/**/click-bindings-cache.*"
        "Account/**/AddOns.txt"
        "Account/**/cache.md5"
      ];
    };
  };

  programs.wow = {
    # Game Mode's gamescope gives apps an X display, not WAYLAND_DISPLAY.
    wayland = false;
    # Edit Mode layout picked at login. Create it in game under this exact name.
    uiLayoutName = "Steam Deck";
  };

  # Note: programs.home-manager.enable is already set in essentials
}
