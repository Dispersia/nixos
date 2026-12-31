{
  pkgs,
  inputs,
  config,
  lib,
  ...
}:
let
  json = pkgs.formats.json { };
in
{
  # Other modules (e.g. ../open-design) add to this, mainly MCP servers under
  # `mcp.servers`; it is rendered to ~/.config/opencode/opencode.json.
  options.programs.opencode2.settings = lib.mkOption {
    type = json.type;
    default = { };
    description = "Contents of ~/.config/opencode/opencode.json for OpenCode 2.";
  };

  config = {
    home.packages = [
      inputs.llm-agents.packages.${pkgs.stdenv.hostPlatform.system}.opencode2
    ];

    # Model selection comes from OpenCode's own `/model` picker, not config.
    programs.opencode2.settings = {
      "$schema" = "https://opencode.ai/config.json";
      shell = "bash";
    };

    home.file.".config/opencode/opencode.json".source =
      json.generate "opencode.json" config.programs.opencode2.settings;

    home.file.".config/opencode/AGENTS.md".text = ''
      # Workflow

      1. Read the code you will change and its callers, and search for an existing helper before writing one.
      2. For work that spans several files or changes behaviour, write a plan first.
      3. Make one small change at a time and run the project's check after each. Fix the first error before reading the rest.
      4. Before calling a change finished, run the project's checks and tests, and report what was run and what was not verified.

      If the same fix fails twice, stop, write down what you know, and look for the root cause instead of trying a third variation. Never weaken or delete a test to make it pass.
    '';
  };
}
