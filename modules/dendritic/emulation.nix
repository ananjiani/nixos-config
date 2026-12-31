# Dendritic Emulation Module
# RetroDECK, installed declaratively as a system Flatpak via nix-flatpak.
#
# Importing this module enables it. It is separate from gaming.nix because
# nix-flatpak acts on any host with services.flatpak.enable, and the desktop
# manages its Flatpaks by hand.
_:

{
  flake.aspects.emulation.nixos =
    { inputs, lib, ... }:
    {
      imports = [ inputs.nix-flatpak.nixosModules.nix-flatpak ];

      services.flatpak = {
        enable = true;
        packages = [ "net.retrodeck.retrodeck" ];
      };

      # nix-flatpak uses Type=oneshot, so a switch waits for the whole download
      # and fails when offline. exec lets it run in the background.
      systemd.services.flatpak-managed-install.serviceConfig.Type = lib.mkForce "exec";
    };
}
