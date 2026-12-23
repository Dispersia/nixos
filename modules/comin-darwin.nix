{
  config,
  inputs,
  hostName,
  pkgs,
  lib,
  ...
}:
let
  # comin's own darwin module generates this YAML internally and hands the
  # resulting store path to `comin run --config …`. We generate the very same
  # file here so the daemon can read it from the stable /etc/comin.yaml path
  # instead of a store path (see the plist comment below).
  cominConfigLib = import (inputs.comin + "/nix/comin-config.nix") {
    inherit config pkgs lib;
  };

  # PATH entry that never changes: the system profile plus the base system.
  # comin itself, `nix`, `git` and `openssh` all live in /run/current-system/sw
  # (comin's own module puts its package there, the other three are added to
  # environment.systemPackages below), so the daemon still finds every binary it
  # shells out to. /usr/bin also gives the activation the usual system tools
  # (grep, diff, …) that comin's otherwise minimal launchd PATH was missing.
  cominPath = "/run/current-system/sw/bin:/usr/bin:/bin:/usr/sbin:/sbin";
in
{
  imports = [ inputs.comin.darwinModules.comin ];

  services.comin = {
    enable = true;

    # comin's module defaults to `pkgs.comin`, which nixpkgs does not ship.
    package = inputs.comin.packages.${pkgs.stdenv.hostPlatform.system}.comin;

    hostname = hostName;

    # comin defaults the gRPC socket group to the Linux group `users`, which
    # macOS does not have, so the lookup fails and the whole gRPC server
    # refuses to start ("failed to lookup group users: group: unknown group
    # users"). `staff` is the group every regular macOS account belongs to, so
    # the socket (mode 0770) stays reachable without sudo; an empty value skips
    # the chown and leaves it in the daemon group, i.e. root-only.
    grpc.unix_socket_group = "staff";

    remotes = [
      {
        name = "origin";
        url = "https://github.com/Dispersia/nixos";

        branches.main.name = "master";
      }
    ];
  };

  # comin runs the nix-darwin activation as its own child, so anything that
  # makes nix-darwin reload the comin service kills comin — and takes the
  # activation down with it. `system.activationScripts.launchd` reloads a
  # daemon whenever its generated plist differs from the installed one, and the
  # plist comin's module generates embeds store paths: PATH via `makeBinPath [
  # nix git openssh ]`, the comin binary, and the comin.yaml path. Every
  # nixpkgs bump moved PATH, so the reload fired and killed the activation
  # half-way (2026-11-10, and on 2026-11-20 launchd never brought comin back at
  # all). Keep every path in the plist stable so it is byte-identical every
  # generation and the reload never fires.
  environment.systemPackages = [
    config.nix.package
    pkgs.git
    pkgs.openssh
  ];

  environment.etc."comin.yaml".source = cominConfigLib.cominConfigYaml;

  # comin's Darwin deploy runs `$out/activate-user` and then `$out/activate`,
  # but nix-darwin 26.11 folds user activation into the single `activate`
  # script and no longer emits `activate-user`. Every deploy therefore failed
  # with
  #   user activation command .../activate-user fails with ...: no such file
  # even though the build succeeded. Drop in a no-op shim so comin's deploy
  # gets past it; `activate` is what actually performs the user+system
  # activation (it runs the same `userDefaults` / `users` / `userLaunchd`
  # scripts).
  system.systemBuilderCommands = ''
    {
      echo '#!/bin/sh'
      echo 'exit 0'
    } > $out/activate-user
    chmod 0555 $out/activate-user
  '';

  # nix-darwin's boot-time `activate-system` daemon runs whatever
  # `config.system.profile` points at, and that defaults to
  # /nix/var/nix/profiles/system. comin instead advances its own profile
  # (/nix/var/nix/profiles/system-profiles/comin), so without this a reboot
  # would fall back to the last `darwin-rebuild` generation while comin still
  # believed the new one was live (comin PR #232 covers the same gap in comin
  # itself). Point the system profile at comin's so boot matches what comin
  # deployed. Note `darwin-rebuild` still hardcodes the default profile, so on
  # this host comin is the source of truth.
  system.profile = "/nix/var/nix/profiles/system-profiles/comin";

  # Bootstrap for the profile above: it only exists once comin has deployed at
  # least once. On a host brought up with a manual `darwin-rebuild` it is
  # missing, so after the next reboot `activate-system` fails on
  # `cat …/system-profiles/comin/systemConfig`, /run/current-system is never
  # created, and comin (started from /run/current-system/sw/bin) can never run
  # to create it — a deadlock (hit on ML-DWR5XQ9FLW, 2026-12-04 → 12-22).
  # Seed the profile with the generation being activated if it is missing;
  # once comin deploys it takes over the profile as usual.
  system.activationScripts.postActivation.text = ''
    cominProfile=${config.system.profile}
    if [ ! -e "$cominProfile" ]; then
      echo "seeding comin system profile with $systemConfig" >&2
      mkdir -p "$(dirname "$cominProfile")"
      ${config.nix.package}/bin/nix-env -p "$cominProfile" --set "$systemConfig"
    fi
  '';

  launchd.daemons.comin = {
    # Both the binary and the config are addressed through stable paths; any
    # store path here would come back the moment nixpkgs bumps comin, nix, git
    # or openssh.
    command = lib.mkForce "/run/current-system/sw/bin/comin run --config /etc/comin.yaml";
    serviceConfig.EnvironmentVariables.PATH = lib.mkForce cominPath;
  };

  # Belt and braces: if some future change to the comin plist (a comin bump, a
  # label change) does make nix-darwin unload the service mid-activation, put
  # it back. The watchdog is a separate process, so its own reload cannot hurt.
  launchd.daemons.comin-watchdog = {
    script = ''
      plist=/Library/LaunchDaemons/com.github.nlewo.comin.plist

      if /bin/launchctl print system/com.github.nlewo.comin > /dev/null 2>&1; then
        exit 0
      fi

      if [ -f "$plist" ]; then
        echo "comin is not loaded, bootstrapping it" >&2
        /bin/launchctl bootstrap system "$plist"
      fi
    '';

    serviceConfig = {
      RunAtLoad = true;
      StartInterval = 60;
      StandardOutPath = "/var/log/comin-watchdog.log";
      StandardErrorPath = "/var/log/comin-watchdog.log";
    };
  };
}
