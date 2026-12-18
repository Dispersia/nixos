{
  config,
  lib,
  inputs,
  pkgs,
  ...
}:

let
  cfg = config.services.paseo;
  inherit (lib)
    concatStringsSep
    mkEnableOption
    mkIf
    mkOption
    optionalString
    types
    ;

  home = config.users.users.${cfg.user}.home;

  # Paseo's OpenCode provider runs the `opencode` CLI from its PATH. This host
  # installs OpenCode 2 from numtide/llm-agents, whose binary is `opencode2`, so
  # expose it under the name Paseo looks for — the same trick the Kimaki module
  # uses with OPENCODE_PATH. Without this, Paseo would run whatever `opencode`
  # the login shell happens to have (possibly OpenCode 1, which it rejects).
  opencodeShim = pkgs.runCommand "paseo-opencode-shim" { } ''
    mkdir -p $out/bin
    ln -s ${cfg.opencodePackage}/bin/opencode2 $out/bin/opencode
  '';

  # Paseo launches coding-agent CLIs as the service user, so it needs the login
  # shell's PATH: the shim first, then the user's profiles and the system paths.
  # git is kept on PATH because Paseo creates worktrees for the agents it starts.
  path = concatStringsSep ":" [
    "${opencodeShim}/bin"
    "${cfg.opencodePackage}/bin"
    "${pkgs.git}/bin"
    "${home}/.nix-profile/bin"
    "/etc/profiles/per-user/${cfg.user}/bin"
    "/run/current-system/sw/bin"
  ];

  # A wrapper rather than a plain ProgramArguments: it has to create the
  # password on first start and translate the options into the environment
  # variables `paseo-server` reads. Like the Kimaki unit, `command` (not a
  # hand-written ProgramArguments) gets the /bin/wait4path boot guard.
  start = pkgs.writeShellApplication {
    name = "paseo-server";
    runtimeInputs = [ pkgs.coreutils ];
    text = ''
      set -eu

      export HOME=${lib.escapeShellArg home}
      export TMPDIR="''${TMPDIR:-/tmp}"

      # The daemon hashes this at startup. Keep the secret out of the world-
      # readable store; generate it once (mode 0600) and reuse it. Delete the
      # file to rotate the password.
      password_file=${lib.escapeShellArg cfg.passwordFile}
      if [ ! -s "$password_file" ]; then
        umask 077
        mkdir -p "$(dirname "$password_file")"
        ${pkgs.openssl}/bin/openssl rand -base64 24 | tr -d '\n' > "$password_file"
      fi
      PASEO_PASSWORD="$(cat "$password_file")"
      export PASEO_PASSWORD

      export PASEO_HOME=${lib.escapeShellArg cfg.dataDir}
      mkdir -p "$PASEO_HOME"

      export PASEO_LISTEN=${lib.escapeShellArg "${cfg.host}:${toString cfg.port}"}

      # The bundled web UI shares the daemon port. Upstream disables it outside
      # Docker by default; here it is the whole point of the service.
      export PASEO_WEB_UI_ENABLED=true

      export PASEO_TRUSTED_PROXIES=${lib.escapeShellArg (concatStringsSep "," cfg.trustedProxies)}

      ${optionalString (cfg.hostnames != [ ]) ''
        export PASEO_HOSTNAMES=${lib.escapeShellArg (concatStringsSep "," cfg.hostnames)}
      ''}

      exec ${cfg.package}/bin/paseo-server ${optionalString (!cfg.relay) "--no-relay"}
    '';
  };
in
{
  options.services.paseo = {
    enable = mkEnableOption "Paseo, a self-hosted daemon and web UI for coding agents";

    user = mkOption {
      type = types.str;
      description = ''
        User the daemon runs as. It needs that user's home to see the same
        agent CLIs, credentials and projects as the login shell.
      '';
    };

    package = mkOption {
      type = types.package;
      default = pkgs.paseo;
      defaultText = lib.literalExpression "pkgs.paseo";
      description = "The Paseo package to run (provides `paseo-server`).";
    };

    opencodePackage = mkOption {
      type = types.package;
      default = inputs.llm-agents.packages.${pkgs.stdenv.hostPlatform.system}.opencode2;
      defaultText = lib.literalExpression "inputs.llm-agents.packages.\${pkgs.stdenv.hostPlatform.system}.opencode2";
      description = ''
        OpenCode 2 package exposed to Paseo as `opencode`. Paseo runs OpenCode
        through the `opencode` CLI on its PATH and needs version 2.0.10 or later.
      '';
    };

    dataDir = mkOption {
      type = types.str;
      default = "${home}/.paseo";
      defaultText = lib.literalExpression ''"''${config.users.users.<name>.home}/.paseo"'';
      description = ''
        Directory for Paseo state (PASEO_HOME): agents, config, worktrees and
        logs.
      '';
    };

    host = mkOption {
      type = types.str;
      default = "0.0.0.0";
      description = ''
        Interface the daemon binds. It has to be reachable at the machine's
        tailnet name for the home-server gateway to proxy it; binding beyond
        loopback requires the password, which is generated on first start.
      '';
    };

    port = mkOption {
      type = types.port;
      default = 6767;
      description = "TCP port for the daemon and its bundled web UI.";
    };

    hostnames = mkOption {
      type = types.listOf types.str;
      default = [ ];
      example = [ "ai.home.arpa" ];
      description = ''
        Extra Host names the daemon accepts (DNS-rebinding protection), e.g. the
        name a reverse proxy preserves. Localhost and IP addresses are always
        allowed.
      '';
    };

    trustedProxies = mkOption {
      type = types.listOf types.str;
      default = [ ];
      example = [ "192.168.4.50" ];
      description = ''
        Reverse proxies allowed to set X-Forwarded-* headers, so the UI
        connects back over the scheme the proxy terminated (wss:// vs ws://).
      '';
    };

    relay = mkOption {
      type = types.bool;
      default = false;
      description = ''
        Enable Paseo's end-to-end encrypted relay for pairing the mobile and
        desktop apps from outside the tailnet. Off keeps the daemon reachable
        only on this network.
      '';
    };

    passwordFile = mkOption {
      type = types.str;
      default = "${home}/.config/paseo-password";
      defaultText = lib.literalExpression ''"''${config.users.users.<name>.home}/.config/paseo-password"'';
      description = ''
        File holding the daemon password, created with a random value on first
        start (mode 0600). Delete it to rotate the password.
      '';
    };
  };

  config = mkIf cfg.enable {
    # A system service (not a user unit) so it starts at boot without a
    # logged-in session. Logs: journalctl -u paseo -f
    systemd.services.paseo = {
      description = "Paseo coding-agent daemon and web UI";

      wantedBy = [ "multi-user.target" ];
      wants = [ "network-online.target" ];
      after = [
        "network.target"
        "network-online.target"
      ];

      serviceConfig = {
        Type = "simple";
        User = cfg.user;
        Group = config.users.users.${cfg.user}.group;
        WorkingDirectory = home;
        Restart = "always";
        RestartSec = 5;
        ExecStart = "${start}/bin/paseo-server";
        Environment = [
          "HOME=${home}"
          "PATH=${path}"
        ];
      };
    };
  };
}
