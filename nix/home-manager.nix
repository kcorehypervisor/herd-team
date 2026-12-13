{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.programs.herd-team;
  inherit (lib)
    mkEnableOption
    mkOption
    mkIf
    types
    ;

  defaultModels = {
    designer = "claude-agent/opus";
    programmer = "deepseek/deepseek-v4-pro";
    verifier = "claude-agent/opus";
    coordinator = "claude-agent/opus";
  };

  defaultProviders = {
    deepseek = {
      npm = "@ai-sdk/openai-compatible";
      name = "DeepSeek";
      options = {
        baseURL = "https://api.deepseek.com/v1";
        apiKey = "{env:DEEPSEEK_API_KEY}";
      };
      models = {
        deepseek-v4-pro = {
          name = "DeepSeek V4 Pro";
          limit = {
            context = 1048576;
            output = 262144;
          };
          interleaved = {
            field = "reasoning_content";
          };
          options = {
            reasoningEffort = "high";
            thinking = {
              type = "enabled";
            };
          };
        };
        deepseek-v4-flash = {
          name = "DeepSeek V4 Flash";
          limit = {
            context = 1048576;
            output = 262144;
          };
          interleaved = {
            field = "reasoning_content";
          };
          options = {
            reasoningEffort = "high";
            thinking = {
              type = "enabled";
            };
          };
        };
      };
    };
    # OpenAI Platform API (Codex models when keyed that way). Prefer
    # `opencode auth login` + ChatGPT for subscription Codex usage.
    openai = {
      npm = "@ai-sdk/openai";
      name = "OpenAI";
      options = {
        apiKey = "{env:OPENAI_API_KEY}";
      };
      models = {
        "gpt-5.2-codex" = {
          name = "GPT 5.2 Codex";
        };
        "gpt-5.1-codex" = {
          name = "GPT 5.1 Codex";
        };
      };
    };
    xai = {
      npm = "@ai-sdk/openai-compatible";
      name = "xAI";
      options = {
        baseURL = "https://api.x.ai/v1";
        apiKey = "{env:XAI_API_KEY}";
      };
      models = {
        "grok-4" = {
          name = "Grok 4";
        };
        "grok-3" = {
          name = "Grok 3";
        };
      };
    };
  };

  skillDirs = {
    designer = ../skills/designer;
    programmer = ../skills/programmer;
    adversarial-verifier = ../skills/adversarial-verifier;
    coordinator = ../skills/coordinator;
    pr-writer = ../skills/pr-writer;
  };

  opencodeJson = pkgs.writeText "herd-team-opencode.json" (
    builtins.toJSON (
      {
        "$schema" = "https://opencode.ai/config.json";
        model = cfg.models.designer;
        permission = "allow";
        provider = cfg.providers;
        agents = {
          designer = {
            description = "herd-team designer";
            model = cfg.models.designer;
          };
          programmer = {
            description = "herd-team programmer";
            model = cfg.models.programmer;
          };
          verifier = {
            description = "herd-team adversarial verifier";
            model = cfg.models.verifier;
          };
          coordinator = {
            description = "herd-team coordinator";
            model = cfg.models.coordinator;
          };
        };
      }
      // lib.optionalAttrs (cfg.mcp != { }) { mcp = cfg.mcp; }
    )
  );

  agentsMd =
    if cfg.agentsText != null then
      pkgs.writeText "herd-team-AGENTS.md" cfg.agentsText
    else if cfg.agentsFile != null then
      cfg.agentsFile
    else
      pkgs.writeText "herd-team-AGENTS.md" ''
        # herd-team global OpenCode rules

        - Prefer evidence before the first edit.
        - Do not weaken adversarial tests to get green.
        - Ask when a requirement has two reasonable readings.
      '';

  workspaceManifest =
    name: ws:
    pkgs.writeText "herd-team-workspace-${name}.json" (builtins.toJSON {
      name = name;
      path = ws.path;
      projects = map (r: {
        name = r.name;
        url = r.url;
        path = r.name;
      }) ws.repos;
    });
in
{
  options.programs.herd-team = {
    enable = mkEnableOption "herd-team";

    package = mkOption {
      type = types.package;
      default = pkgs.herd-team;
      description = "herd-team package";
    };

    installCliTools = mkOption {
      type = types.bool;
      default = true;
      description = "Also install claude-code, codex, grok-cli, and the pinned opencode into the user profile";
    };

    models = mkOption {
      type = types.attrsOf types.str;
      default = defaultModels;
      description = "Role to OpenCode model map";
    };

    providers = mkOption {
      type = types.attrs;
      default = defaultProviders;
      description = "OpenCode provider definitions written to ~/.config/opencode/opencode.json";
    };

    mcp = mkOption {
      type = types.attrs;
      default = { };
      description = "Optional OpenCode MCP server map (host-specific; keep secrets out of git)";
    };

    agentsText = mkOption {
      type = types.nullOr types.str;
      default = null;
      description = "Contents of ~/.config/opencode/AGENTS.md";
    };

    agentsFile = mkOption {
      type = types.nullOr types.path;
      default = null;
      description = "Path whose contents become ~/.config/opencode/AGENTS.md";
    };

    skills = mkOption {
      type = types.attrsOf types.path;
      default = { };
      description = "Extra or overriding skills keyed by id";
    };

    workspaces = mkOption {
      type = types.attrsOf (
        types.submodule {
          options = {
            path = mkOption { type = types.str; };
            repos = mkOption {
              type = types.listOf (
                types.submodule {
                  options = {
                    url = mkOption { type = types.str; };
                    name = mkOption { type = types.str; };
                  };
                }
              );
              default = [ ];
            };
          };
        }
      );
      default = { };
      description = "Declarative workspace manifests. Cloning happens via herd-team ws sync.";
    };
  };

  config = mkIf cfg.enable {
    home.packages =
      [ cfg.package ]
      ++ lib.optionals cfg.installCliTools [
        pkgs.opencode
        pkgs.claude-code
        pkgs.codex
        pkgs.grok-cli
      ];

    home.sessionVariables.OPENCODE_CLAUDE_PATH = lib.getExe pkgs.claude-code;

    # Symlink individual files only — never the whole opencode directory.
    xdg.configFile = {
      "opencode/AGENTS.md".source = agentsMd;
      "opencode/opencode.json".source = opencodeJson;
      "herd-team/team.conf".source = ../team.conf;
    }
    // lib.mapAttrs' (
      name: dir:
      lib.nameValuePair "opencode/skills/${name}/SKILL.md" {
        source = "${dir}/SKILL.md";
      }
    ) (skillDirs // cfg.skills)
    // lib.mapAttrs' (
      name: ws:
      lib.nameValuePair "herd-team/workspaces/${name}.json" {
        source = workspaceManifest name ws;
      }
    ) cfg.workspaces;
  };
}
