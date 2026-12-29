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

    # Default every OpenCode 2 session to DeepSeek V4.1 Flash through OpenRouter.
    # Authenticate the provider first with `opencode auth login openrouter`
    # (or `/login` inside a Kimaki channel).
    programs.opencode2.settings = {
      "$schema" = "https://opencode.ai/config.json";
      model = "openrouter/deepseek/deepseek-v4.1-flash-1214";
    };

    home.file.".config/opencode/opencode.json".source =
      json.generate "opencode.json" config.programs.opencode2.settings;
  };
}
