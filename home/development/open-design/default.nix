{
  pkgs,
  inputs,
  config,
  options,
  lib,
  ...
}:
let
  # The daemon's better-sqlite3 native build needs Apple's cctools `libtool`
  # on PATH on macOS; the upstream derivation does not add it, so append
  # cctools to nativeBuildInputs there. The web frontend is a static Next.js
  # build and needs no toolchain fix.
  openDesign = config.services.open-design;
  openDesignPackage =
    inputs.open-design.packages.${pkgs.stdenv.hostPlatform.system}.daemon.overrideAttrs
      (
        old:
        lib.optionalAttrs pkgs.stdenv.hostPlatform.isDarwin {
          nativeBuildInputs = (old.nativeBuildInputs or [ ]) ++ [ pkgs.cctools ];
        }
      );
in
{
  # Vendored (and de-deprecated) copy of the module upstream retired in
  # nexu-io/open-design#7644; see home-manager.nix.
  imports = [
    (import ./home-manager.nix {
      moduleCommon = import ./module-common.nix;
      flake = inputs.open-design;
    })
  ];

  config = lib.mkMerge [
    {
      # Daemon API on `port` (7457), static web UI on `webFrontend.port` (5174).
      services.open-design = {
        enable = true;
        autoStart = true;
        webFrontend.enable = true;
        package = openDesignPackage;
      };
    }

    # When the OpenCode module is also imported, register the stdio bridge
    # that `od mcp install opencode` would otherwise write by hand. OpenCode 2
    # nests server definitions under `mcp.servers`; a bare `mcp.<name>` key is
    # V1 syntax and OpenCode 2 ignores it silently.
    (lib.optionalAttrs (options ? programs.opencode2.settings) {
      programs.opencode2.settings.mcp.servers.open-design = {
        type = "local";
        command = [
          (lib.getExe openDesign.package)
          "mcp"
          "--daemon-url"
          "http://127.0.0.1:${toString openDesign.port}"
        ];
        environment.OD_DATA_DIR = "${config.home.homeDirectory}/.od";
      };
    })
  ];
}
