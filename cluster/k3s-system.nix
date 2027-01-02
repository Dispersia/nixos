# NixOS guest that runs the single-node k3s cluster for the Mac mini.
#
# It is evaluated for aarch64-linux (the guest) with `virtualisation.host.pkgs`
# pointing at aarch64-darwin, so `system.build.vm` is a host-side runner script
# driven by Apple's Virtualization.framework (vzvm) instead of QEMU.
{ inputs }:
inputs.nixpkgs.lib.nixosSystem {
  system = "aarch64-linux";
  specialArgs = { inherit inputs; };
  modules = [
    "${inputs.nixpkgs}/nixos/modules/virtualisation/vz-vm.nix"
    ./k3s-vm.nix
  ];
}
