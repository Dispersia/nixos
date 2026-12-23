{
  inputs,
  pkgs,
  ...
}:
{
  imports = [ inputs.comin.nixosModules.comin ];

  services.comin = {
    enable = true;

    # comin's module defaults to `pkgs.comin`, which nixpkgs does not ship.
    package = inputs.comin.packages.${pkgs.stdenv.hostPlatform.system}.comin;

    remotes = [
      {
        name = "origin";
        url = "https://github.com/Dispersia/nixos";

        branches.main.name = "master";
      }
    ];
  };
}
