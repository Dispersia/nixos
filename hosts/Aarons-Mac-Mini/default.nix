{
  config,
  pkgs,
  inputs,
  hostName,
  username,
  ...
}:
{
  imports = [
    ../../modules/darwin-system.nix
    ../../modules/comin-darwin.nix
    ../../modules/forge-neo-darwin.nix
    ../../modules/kimaki-darwin.nix
    ../../modules/paseo-darwin.nix
    ../../modules/tailnet-gateway-darwin.nix
    ../../cluster/darwin.nix


    # The sidecar modules now come from the YomiFin repository's own flakes
    # (see the `yomifin-ocr` / `yomifin-upscale` inputs in flake.nix) instead of
    # the vendored copies this host used to carry.
    inputs.yomifin-ocr.darwinModules.default
    inputs.yomifin-upscale.darwinModules.default
  ];

  # Image generation WebUI. The first start installs torch and friends into
  # ~/ForgeNeo/venv (a few GB, takes a few minutes); after that, models go in
  # ~/ForgeNeo/models/<type>/ and extensions in ~/ForgeNeo/extensions/.
  #
  # Disabled on this host: the module and its options stay, but no launchd
  # daemon is deployed. Flip `enable` back to true to bring it up again.
  services.forge-neo = {
    enable = false;
    user = username;
  };

  # One OCR sidecar instead of two. The module's store build on 8642 was the
  # same engines with the same models loaded, a second copy of the same
  # multi-gigabyte process, and it could not serve the plugin's settings anyway
  # (no `mlx` extra, so no PaddleOCR-VL). It is replaced by the checkout daemon
  # above, which Jellyfin and the upscale sidecar's lettering pass both talk to.
  #
  # The module needs no rebuild to be restored: delete this line and the
  # `launchd.daemons` block, and the store build comes back on 8642.
  services.yomifin.ocr.enable = false;

  # YomiFin's sidecars moved into the yomifin namespace of the k3s cluster
  # (cluster/manifests + yomifin/deploy). Keep the declared module options
  # disabled so the old launchd services cannot compete for the ports.
  services.yomifin.upscale = {
    enable = false;
    user = username;
    authTokenFile = "/Users/dispe/.config/yomifin-ocr/token";
  };

  services.k3sCluster.enable = true;

  services.tailscale.enable = true;

  # Kimaki (the Discord bot for OpenCode 2) in gateway mode. It starts at
  # login and keeps running; the first start prints a one-time install URL in
  # ~/Library/Logs/kimaki.log that has to be authorized once in Discord.
  services.kimaki = {
    enable = true;
    user = username;
    machineName = hostName;
  };

  # Paseo: a self-hosted daemon and web UI that orchestrates coding agents
  # (OpenCode, Claude Code, Codex, ...). home-server proxies it as
  # https://ai.home.arpa (see hosts/home-server/media.nix); the daemon password
  # is generated on first start in ~/.config/paseo-password.
  services.paseo = {
    enable = true;
    user = username;
    # The proxy preserves the Host header, so the daemon has to accept it.
    hostnames = [ "ai.home.arpa" ];
    trustedProxies = [
      "192.168.4.50"
      "100.84.150.49"
    ];
  };

  # Browser-trusted HTTPS gateway over the tailnet, the macOS equivalent of the
  # home-server's tailnetGateway: https://<hostname>/ lists the routes below.
  # Add a service with `routes.<name>.port` once it listens on loopback.
  services.tailnetGateway = {
    enable = true;
    hostname = "aarons-mac-mini.tail7c1ddb.ts.net";
    # Traefik in the k3s cluster owns all path routing (/tutor, /garment-lab,
    # /mirage, /datum, /kiln, /mediarium, /yomifin/...), so the tailnet gateway
    # proxies the whole root to it unchanged.
    upstreamPort = config.services.k3sCluster.httpPort;
  };

  # Reach the Mac itself over the tailnet (also serves as the SSH host for the
  # comin deploy, and for remote diagnostics). Same hardening as the servers.
  services.openssh = {
    enable = true;
    extraConfig = ''
      PasswordAuthentication no
      KbdInteractiveAuthentication no
      PermitRootLogin no
    '';
  };

  users.knownUsers = [ "${username}" ];
  users.users.${username} = {
    home = "/Users/${username}";
    uid = 501;
    shell = pkgs.nushell;

    # Same identities that can log in to the other servers (home-server).
    # nix-darwin exposes these via
    # /etc/ssh/nix_authorized_keys.d/<user> and an sshd AuthorizedKeysCommand.
    openssh.authorizedKeys.keys = [
      "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABgQDdHpd3gl8yy7jn4YPArVSj6bBNwaSMs8aewIF2/rmSqKy7yVfXdND3wESZHqH5FV69pQrEHk6ANe6nKmIqG+bKQ3UjLCJh9X+g7Ox8ZZBN7uakHYtetF9KtX3+h6hUBUsBDQvqdJucsUHZAz5P0tv+Zm+GsUuAscAu0wF7ZSOXtSX1MgJ4N86YnFCmYZEQ8Uvn7QJqmIm+1/SkIQLoSb8W1ZE8pygvjPwEK8Jc2hTl7WsmQt/xAeaOqY5Rk6dJM3Np9Rh6XY3LZOBck6ZwsSvIzK4imzhnUItscgu8lVmNX7s4bMlQz95270Hyby5ZcoM3xPlzhnA4dR5Z+ve55g+aHLhc/wdem+N2slVBhigvo0pHfKsoc+qNjcvqiUcrEurhlMV14kwLWaNGZz67qw9G2zt/SM+/RRVjvpHzvslXf85+dTJz9fP3XE3Cs6uGUW6tAhbIfsCbZ7V9tCnElGEyEd5ldpvYUPCsUby1nUvp3hI0ogioHQ20XFx6ufQrDas= dispe@desktop"
      "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABgQDvZJllZzaxzzsigwwN4UdTfrb3xDkZuZY9n2H13XawBXi88bRrHLfFiSOoJjJAbm166lNoaFoewf4cw4xGZNj/1UCPQlHEzFZTe3TiNooOuB5qrPe6mhDVx97QyDVC1ZBmO+WgDnJXx6V6DfAsROzswu4410uIswk+5gommpG4aro00yrdoABtCdaUpwWLdO6iU8nzVFoa3J6+nIuOx4IFWNepM/2FqFbHtJ4SxpH9ZzeHl26d+RG2L0kD7YKSBxS1eP6ayLqCMKaCqqOPUN+kUxqA9GkJGXi57LYR+uY5Ftzh5WP+Fm8dAKz3yQfLaycvaOx6noor6Hhbh1I3234w3O3SJGNbRTPcAAjbRfeVNjFU8/xuHGnq1haLMUq1Zact5UYtwJ9JGIf7fNQ4/w7qho3xyhIRqdeq3uLdpe90zd0PA70oH3aQK46spB9pIXe2dYfd+HK3QtLcDrB/vlwTqfjQnjmEJijMlTnY5pVH4gzlBVWdztMn6i+0jAsTRD8= dispe@Aarons-Mac-Mini.local"
      # home-server, for remote diagnostics over the tailnet (no password auth).
      "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABgQDKOu9pikyjyjR3/Tye9Kc8bX94n2l9kpRZwin9bp/Z36no0CXYzyTiBLRd/dkMafkfITGeDHA1lenqGt7ZDBAQufW8c82Zf+w6fVHULv63Vk64Vm1Cpnpx6FLW3xd3DiEqK0zQc3OKG9gIWJgKzghly0G/ER9SU32o9+lM2GLniehUTRG0F+5G4RYS3lmdO9OUfkxTisT8xE0VPrhaLa0mu4fDPPRjRgRIas1+C9nu+00hlQloouVOoluHEIIVvAK26gy7Tyusk/MVVuU0Fw1w9Xk20AiOTyqyXcnQzYvAFqWVN24eA/zLGUpXEhf/5o3aAl6797V/Bei7T7Nu9uSCcv8weDqY5O64gt8gkI0z3qPM0dth6IOkwXO0p5Etyev11nayzC8G7/BX3LaSTW3wv8xKr67M7AixaayxEiIWv28DT44z/tFzDCQvBZFcElsaI7F0+BZxKc4wd4+k9iNjGiXcab+zscW3bODCumivJawHoMXUIsdlHc0/IMY7Ctk= dispe@home-server"
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIK3l1mK1GwXy63qvLCikygZSm+Sgvfv4MJcdIcmFPFR8 dispersias@gmail.com"
    ];
  };

  system.primaryUser = username;

  homebrew.enable = false;

  system.stateVersion = 6;

  power = {
    sleep = {
      computer = "never";
      harddisk = "never";
    };

    restartAfterPowerFailure = true;
    restartAfterFreeze = true;
  };

  system.activationScripts.disableSleep.text = ''
    echo "configuring always-on server power settings..." >&2
    /usr/bin/pmset -a sleep 0
    /usr/bin/pmset -a disablesleep 1
  '';
}
