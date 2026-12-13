{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.services.herd-team;
  inherit (lib)
    mkEnableOption
    mkOption
    mkIf
    mkDefault
    types
    ;

  opencode = pkgs.opencode;
  opencodeBin = lib.getExe opencode;
  envFile = "${cfg.home}/.config/opencode/server.env";
  url = "http://${cfg.server.bindAddress}:${toString cfg.server.port}";
in
{
  options.services.herd-team = {
    enable = mkEnableOption "herd-team system packages and optional OpenCode server";

    user = mkOption {
      type = types.str;
      description = "User that owns the OpenCode server and config directory";
    };

    group = mkOption {
      type = types.str;
      default = "users";
      description = "Group for the OpenCode config directory";
    };

    home = mkOption {
      type = types.str;
      description = "Home directory for the OpenCode user";
    };

    server = {
      enable = mkEnableOption "opencode-web systemd service" // {
        default = true;
      };

      bindAddress = mkOption {
        type = types.str;
        default = "127.0.0.1";
        description = "Hostname passed to `opencode serve --hostname`";
      };

      port = mkOption {
        type = types.port;
        default = 4096;
        description = "Port for `opencode serve`";
      };
    };

    installVscodeExtension = mkOption {
      type = types.bool;
      default = true;
      description = "Install the sst-dev.opencode VS Code extension via Home Manager for cfg.user";
    };
  };

  config = mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.user != "";
        message = "services.herd-team.user must be set";
      }
      {
        assertion = cfg.home != "";
        message = "services.herd-team.home must be set";
      }
    ];

    environment.systemPackages = [
      opencode
      pkgs.claude-code
      pkgs.codex
      pkgs.antigravity-cli
      pkgs.grok-cli
      pkgs.herd-team
      (pkgs.writeShellScriptBin "opencode-attach" ''
        if [ ! -x ${opencodeBin} ]; then
          echo "opencode is not installed at ${opencodeBin}" >&2
          exit 127
        fi
        # The client sends this as basic auth. The username is fixed as "opencode".
        if [ -r ${envFile} ]; then
          set -a
          # shellcheck disable=SC1090
          . ${envFile}
          set +a
        fi
        exec ${opencodeBin} --server ${url} "$@"
      '')
    ];

    environment.shellAliases.openc = "opencode-attach";

    # sst-dev.opencode types `opencode` into a terminal. A bare invocation
    # joins the web service instead of starting a second server.
    environment.interactiveShellInit = ''
      opencode() {
        if [ ! -x ${opencodeBin} ]; then
          echo "opencode is not installed at ${opencodeBin}" >&2
          return 127
        fi
        if [ "$#" -eq 0 ]; then
          opencode-attach
          return
        fi
        ${opencodeBin} "$@"
      }
    '';

    systemd.tmpfiles.rules = [
      "d ${cfg.home}/.config/opencode 0700 ${cfg.user} ${cfg.group} - -"
    ];

    systemd.services.opencode-web = mkIf cfg.server.enable {
      description = "opencode web UI and server on ${url}";
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];
      wantedBy = [ "multi-user.target" ];

      path = [
        "/run/current-system/sw"
        "/etc/profiles/per-user/${cfg.user}"
      ];

      environment = {
        HOME = cfg.home;
        BROWSER = "true";
        # Claude Agent uses the Claude Code login, not an Anthropic API key.
        OPENCODE_CLAUDE_PATH = lib.getExe pkgs.claude-code;
      };

      serviceConfig = {
        Type = "simple";
        User = cfg.user;
        Group = cfg.group;
        WorkingDirectory = cfg.home;
        EnvironmentFile = "-${envFile}";
        ExecStart = "${opencodeBin} serve --hostname ${cfg.server.bindAddress} --port ${toString cfg.server.port}";
        Restart = "on-failure";
        RestartSec = 5;
      };
    };

    home-manager.users.${cfg.user} = mkIf cfg.installVscodeExtension {
      programs.vscode = {
        enable = mkDefault true;
        package = mkDefault pkgs.vscode;
        profiles.default.extensions = pkgs.vscode-utils.extensionsFromVscodeMarketplace [
          {
            name = "opencode";
            publisher = "sst-dev";
            version = "1.0.1";
            sha256 = "1inyf85cg8a6sxf2dvbjwng71mbv2dldnvzz2xxqy3g06xj6f81p";
          }
        ];
      };
    };
  };
}
