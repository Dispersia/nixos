{
  pkgs,
  lib,
  username,
  ...
}:
{
  nix.settings = {
    experimental-features = [
      "nix-command"
      "flakes"
    ];

    substituters = [
      "https://cache.nixos.org"
    ];

    builders-use-substitutes = true;

    # Safety floor for a small disk: while a build is running, if free space on
    # the /nix volume drops below this, the daemon runs a GC mid-build. Note it
    # only reclaims *dead* store paths, never old generations, so it is a floor,
    # not the fix; see nix.gc below.
    min-free = "15G";
    # max-free: left at its default (infinity = free all garbage).
  };

  # Hard-link identical files so successive rebuilds stop storing duplicate
  # copies. Do NOT use nix.settings.auto-optimise-store here: nix-darwin asserts
  # it corrupts the store and points at this option instead.
  nix.optimise.automatic = true;
  nix.optimise.interval = [ { Hour = 4; Minute = 15; } ];

  nix.gc = {
    automatic = lib.mkDefault true;
    # Daily, not the nix-darwin default of Sunday 03:15: 50+ builds a day kept
    # for a week is what pushed the mini down to ~9G free.
    interval = lib.mkDefault [ { Hour = 4; Minute = 0; } ];
    options = lib.mkDefault " --delete-older-than 3d";
  };

  nixpkgs.config.allowUnfree = true;

  fonts = {
    packages = with pkgs; [
      material-design-icons

      noto-fonts
      noto-fonts-cjk-sans
      noto-fonts-color-emoji

      nerd-fonts.symbols-only
      nerd-fonts.fira-code
      nerd-fonts.jetbrains-mono
    ];
  };
}
