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
      shell = "bash";

      # OpenCode's root `model` does not retain a `#variant`, so make max reasoning
      # the model default for every session and agent. Explicit `/model-variant`
      # picks still override this.
      providers.openrouter.models."deepseek/deepseek-v4.1-flash-1214" = {
        # Send OpenRouter's `max_tokens` (not `max_completion_tokens`) and keep the
        # model's output budget aligned with the 65536-token request cap.
        compatibility.maxTokensField = "max_tokens";
        limit.output = 65536;

        settings = {
          reasoning.effort = "max";
          provider = {
            quantizations = [ "fp8" ];
            order = [
              "CoreWeave"
              "Alibaba Cloud Int."
              "DeepInfra"
            ];
            allow_fallbacks = true;
            require_parameters = true;
          };
        };

        body = {
          temperature = 1.0;
          top_p = 0.95;
          max_tokens = 65536;
        };
      };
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
