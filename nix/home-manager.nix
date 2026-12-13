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
    designer = "opus-4.5";
    programmer = "deepseek/deepseek-v4-pro";
    verifier = "gemini-4-hydrogen-high";
    coordinator = "opus-4.5";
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
  };

  skillDirs = {
    designer = ../skills/designer;
    programmer = ../skills/programmer;
    adversarial-verifier = ../skills/adversarial-verifier;
    coordinator = ../skills/coordinator;
    pr-writer = ../skills/pr-writer;
  };

  allSkills = skillDirs // cfg.skills;

  rulesFile =
    if cfg.agentsFile != null then
      cfg.agentsFile
    else if cfg.agentsText != null then
      pkgs.writeText "herd-team-AGENTS.md" cfg.agentsText
    else
      ../rules/AGENTS.md;

  memoryFile = ../memory/shared.md;

  opencodeJson = pkgs.writeText "herd-team-opencode.json" (
    builtins.toJSON (
      {
        "$schema" = "https://opencode.ai/config.json";
        model = cfg.models.programmer;
        permission = "allow";
        provider = cfg.providers;
        agents = {
          programmer = {
            description = "herd-team programmer (DeepSeek or local Qwen)";
            model = cfg.models.programmer;
          };
        };
      }
      // lib.optionalAttrs (cfg.mcp != { }) { mcp = cfg.mcp; }
    )
  );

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

  skillHomeFiles = lib.concatMapAttrs (
    name: dir:
    let
      src = "${dir}/SKILL.md";
    in
    {
      ".config/herd-team/skills/${name}/SKILL.md".source = src;
      ".config/opencode/skills/${name}/SKILL.md".source = src;
      ".claude/skills/${name}/SKILL.md".source = src;
      ".codex/skills/${name}/SKILL.md".source = src;
      ".gemini/skills/${name}/SKILL.md".source = src;
      ".agents/skills/${name}/SKILL.md".source = src;
    }
  ) allSkills;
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
      description = "Install claude-code, codex, antigravity-cli, grok-cli, and pinned opencode";
    };

    models = mkOption {
      type = types.attrsOf types.str;
      default = defaultModels;
      description = "Role to model map. OpenCode JSON only uses programmer.";
    };

    providers = mkOption {
      type = types.attrs;
      default = defaultProviders;
      description = "OpenCode providers (DeepSeek here; host adds local Qwen)";
    };

    mcp = mkOption {
      type = types.attrs;
      default = { };
      description = "Optional OpenCode MCP server map (host-specific; keep secrets out of git)";
    };

    agentsText = mkOption {
      type = types.nullOr types.str;
      default = null;
      description = "Override contents of the canonical rules file";
    };

    agentsFile = mkOption {
      type = types.nullOr types.path;
      default = null;
      description = "Override path for the canonical rules file";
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
      description = "Declarative workspace manifests. Cloning happens via ht ws sync.";
    };
  };

  config = mkIf cfg.enable {
    home.packages =
      [ cfg.package ]
      ++ lib.optionals cfg.installCliTools [
        pkgs.opencode
        pkgs.claude-code
        pkgs.codex
        pkgs.antigravity-cli
        pkgs.grok-cli
      ];

    home.sessionVariables.OPENCODE_CLAUDE_PATH = lib.getExe pkgs.claude-code;

    home.file = {
      ".config/herd-team/rules/AGENTS.md".source = rulesFile;
      ".config/herd-team/memory/shared.md".source = memoryFile;
      ".config/herd-team/team.conf".source = ../team.conf;
      ".config/opencode/AGENTS.md".source = rulesFile;
      ".config/opencode/memory/shared.md".source = memoryFile;
      ".config/opencode/opencode.json".source = opencodeJson;
      ".claude/CLAUDE.md".source = rulesFile;
      ".claude/memory/shared.md".source = memoryFile;
      ".codex/AGENTS.md".source = rulesFile;
      ".codex/memory/shared.md".source = memoryFile;
      ".gemini/GEMINI.md".source = rulesFile;
      ".gemini/memory/shared.md".source = memoryFile;
    }
    // skillHomeFiles
    // lib.mapAttrs' (
      name: ws:
      lib.nameValuePair ".config/herd-team/workspaces/${name}.json" {
        source = workspaceManifest name ws;
      }
    ) cfg.workspaces;
  };
}
