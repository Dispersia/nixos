{
  config,
  lib,
  inputs,
  pkgs,
  ...
}:

let
  cfg = config.services.kimaki;
  inherit (lib)
    mkEnableOption
    mkIf
    mkOption
    optional
    types
    ;

  home = config.users.users.${cfg.user}.home;

  # Kimaki ships on npm only, so run the published CLI through npx. It needs
  # Node 20+ and git on PATH; both are pinned into the wrapper below.
  kimaki = pkgs.writeShellApplication {
    name = "kimaki";
    runtimeInputs = [
      pkgs.nodejs
      pkgs.git
    ];
    text = ''
      exec ${pkgs.nodejs}/bin/npx --yes ${lib.escapeShellArg "kimaki@${cfg.version}"} "$@"
    '';
  };

  args =
    optional cfg.gateway "--gateway"
    ++ optional (cfg.machineName != "") "--machine-name"
    ++ optional (cfg.machineName != "") cfg.machineName
    ++ optional (!cfg.coordinator) "--coordinator"
    ++ optional (!cfg.coordinator) "false";

  direnvBashEnv = pkgs.writeText "opencode-direnv-bash-env.sh" ''
    if [ -f .envrc ] && [ -z "''${DIRENV_DIR:-}" ]; then
      __opencode_bash_env="''${BASH_ENV:-}"
      unset BASH_ENV
      eval "$(${pkgs.direnv}/bin/direnv export bash 2>/dev/null)"
      if [ -n "''${__opencode_bash_env:-}" ]; then export BASH_ENV="$__opencode_bash_env"; fi
      unset __opencode_bash_env
    fi
  '';
in
{
  options.services.kimaki = {
    enable = mkEnableOption "the Kimaki Discord bot (an OpenCode 2 orchestrator)";

    user = mkOption {
      type = types.str;
      description = ''
        User the bot runs as. It needs that user's home for the OpenCode
        background service, ~/.kimaki and the logs.
      '';
    };

    gateway = mkOption {
      type = types.bool;
      default = true;
      description = ''
        Use gateway mode: Kimaki's shared Discord bot, so there is no Discord
        application to create by hand. The first start prints an install URL
        in the log; open it once in a Discord-logged-in browser and authorize.
      '';
    };

    version = mkOption {
      type = types.str;
      default = "latest";
      example = "1.3.0";
      description = ''
        Kimaki version to run with npx. `latest` checks npm on every start;
        pin a version to freeze updates.
      '';
    };

    machineName = mkOption {
      type = types.str;
      default = "";
      example = "Aarons-Mac-Mini";
      description = ''
        Name shown in this machine's Discord category, `Kimaki <name>`.
        Defaults to the hostname when empty.
      '';
    };

    coordinator = mkOption {
      type = types.bool;
      default = false;
      description = ''
        Coordinator mode: messages in a project channel go to one long
        coordinator session that starts threads for the work. Off (the
        default): every channel message starts its own thread instead. Passed
        to the bot as `--coordinator false` when disabled.
      '';
    };

    opencodePackage = mkOption {
      type = types.package;
      default = inputs.llm-agents.packages.${pkgs.stdenv.hostPlatform.system}.opencode2;
      defaultText = lib.literalExpression "inputs.llm-agents.packages.\${pkgs.stdenv.hostPlatform.system}.opencode2";
      description = ''
        OpenCode 2 package Kimaki drives. Its binary is exported to Kimaki as
        OPENCODE_PATH so Kimaki never falls back to an OpenCode 1 install.
      '';
    };
  };

  config = mkIf cfg.enable {
    environment.systemPackages = [ kimaki ];

    # A system daemon (not a per-user agent) so it starts at boot without a
    # logged-in GUI session, like the yomifin sidecars on this host.
    #
    # Use `command` rather than a hand-written ProgramArguments: nix-darwin
    # wraps it in `/bin/wait4path /nix/store && exec ...`. Without that guard
    # the daemon can lose the boot race against the /nix volume mount, and
    # launchd then marks it "Missing executable detected" and never restarts
    # it (KeepAlive does not apply to that state).
    launchd.daemons.kimaki = {
      command = "${kimaki}/bin/kimaki ${lib.escapeShellArgs args}";
      serviceConfig = {
        Label = "dev.kimaki.bot";
        UserName = cfg.user;
        RunAtLoad = true;
        KeepAlive = true;
        WorkingDirectory = home;
        # Kimaki keeps its own log at ~/.kimaki/kimaki.log; these capture the
        # npx/onboarding output (including the one-time install URL).
        StandardOutPath = "${home}/Library/Logs/kimaki.log";
        StandardErrorPath = "${home}/Library/Logs/kimaki.err.log";
        EnvironmentVariables = {
          HOME = home;
          PATH = "${
            lib.makeBinPath [
              cfg.opencodePackage
              pkgs.nodejs
              pkgs.git
            ]
          }:/usr/bin:/bin:/usr/sbin:/sbin";
          OPENCODE_PATH = "${cfg.opencodePackage}/bin/opencode2";
          BASH_ENV = "${direnvBashEnv}";
        };
      };
    };
  };
}
