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

  skillDirs = {
    designer = ../skills/designer;
    programmer = ../skills/programmer;
    adversarial-verifier = ../skills/adversarial-verifier;
    coordinator = ../skills/coordinator;
    pr-writer = ../skills/pr-writer;
  };

  opencodeJson = pkgs.writeText "herd-team-opencode.json" (
    builtins.toJSON {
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

  workspaceManifest = name: ws: pkgs.writeText "herd-team-workspace-${name}.json" (builtins.toJSON {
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

    models = mkOption {
      type = types.attrsOf types.str;
      default = defaultModels;
      description = "Role to OpenCode model map";
    };

    providers = mkOption {
      type = types.attrs;
      default = {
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
            };
          };
        };
      };
      description = "OpenCode provider definitions written to ~/.config/opencode/opencode.json";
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
    home.packages = [ cfg.package ];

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
