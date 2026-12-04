{ pkgs, ... }:
let
  # Discord 1.0.170+ removed the legacy module updater, so the module
  # symlinks NixOS stages under ~/.config/discord/<version>/modules are no
  # longer registered as a module root and the client dies with
  # "Cannot find module 'discord_desktop_core'". Point the bootstrap at the
  # modules shipped inside the store build instead.
  # https://github.com/NixOS/nixpkgs/issues/587050
  discord = pkgs.discord.override {
    unwrappedDiscord = pkgs.discord.unwrappedDiscord.overrideAttrs (old: {
      nativeBuildInputs = old.nativeBuildInputs ++ [ pkgs.jq ];
      postInstall = (old.postInstall or "") + ''
        for app in $out/opt/*/; do
          jq --arg root "''${app}modules" \
            '. + { disableUpdater: true, localModulesRoot: $root }' \
            "$app/resources/build_info.json" > build_info.json
          install -m444 build_info.json "$app/resources/build_info.json"
        done
      '';
    });
  };
in
{
  imports = [
    ./xivlauncher
    ./heroic
  ];

  home.packages = [
    pkgs.protonup-qt

    (pkgs.symlinkJoin {
      name = "discord";
      paths = [ discord ];
      nativeBuildInputs = [ pkgs.makeWrapper ];
      postBuild = ''
        wrapProgram $out/bin/discord \
          --add-flags "--enable-wayland-ime"
      '';
    })
  ];
}
