{ pkgs, sources }:
let
  inherit (pkgs) lib;
  mkAddon =
    name: source:
    pkgs.runCommand name
      {
        inherit (source) src;
        nativeBuildInputs = [ pkgs.python3 ];
      }
      ''
        python3 ${./unpack.py} "$src" "$out"
        ${patches.${name} or ""}
      '';
  patches.wow-cooldown-manager-centered = ''
    # Show keys for spells inside M6 macros.
    substituteInPlace "$out/CooldownManagerCentered/modules/keybinds.lua" \
      --replace-fail 'local function GetMacroSecondaryActions(macroName)' "$(cat ${./cmc-m6-macro-body.lua})
    local function GetMacroSecondaryActions(macroName)" \
      --replace-fail 'local _, _, body = GetMacroInfo(macroName)' 'local body = GetMacroBody(macroName)'
  '';
in
lib.mapAttrsToList mkAddon (lib.filterAttrs (name: _: lib.hasPrefix "wow-" name) sources)
