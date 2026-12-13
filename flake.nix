{
  description = "herd-team: multi-agent feature pipeline on herdr";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    flake-utils.url = "github:numtide/flake-utils";
  };

  outputs =
    {
      self,
      nixpkgs,
      flake-utils,
    }:
    let
      overlay = final: prev: {
        opencode = final.callPackage ./nix/opencode.nix { };
        herd-team = final.callPackage ./nix/package.nix { };
      };
    in
    flake-utils.lib.eachDefaultSystem (
      system:
      let
        pkgs = import nixpkgs {
          inherit system;
          overlays = [ overlay ];
          config.allowUnfree = true;
        };
      in
      {
        packages.default = pkgs.herd-team;
        packages.herd-team = pkgs.herd-team;
        packages.opencode = pkgs.opencode;
        packages.antigravity-cli = pkgs.antigravity-cli;

        apps.default = {
          type = "app";
          program = "${pkgs.herd-team}/bin/ht";
        };

        devShells.default = pkgs.mkShell {
          packages = with pkgs; [
            herd-team
            jq
            git
            gh
            opencode
            claude-code
            codex
            grok-cli
            antigravity-cli
            shellcheck
            bats
          ];
          HERD_TEAM_ROOT = "${self}";
          HERD_TEAM_TEMPLATES = "${self}/templates";
          HERD_TEAM_PROMPTS = "${self}/prompts";
          OPENCODE_CLAUDE_PATH = pkgs.lib.getExe pkgs.claude-code;
        };

        checks.shellcheck =
          pkgs.runCommand "herd-team-shellcheck"
            {
              nativeBuildInputs = [ pkgs.shellcheck ];
            }
            ''
              shellcheck -x ${self}/bin/herd-team ${self}/lib/*.sh
              touch $out
            '';

        checks.hm-module-options =
          let
            fakeConfig = {
              programs.herd-team = {
                enable = true;
                models = {
                  designer = "opus-4.5";
                  programmer = "deepseek/deepseek-v4-pro";
                  verifier = "gemini-4-hydrogen-high";
                  coordinator = "opus-4.5";
                };
                workspaces.acme = {
                  path = "/mnt/data/dev/acme";
                  repos = [
                    {
                      url = "git@example.com:acme/api.git";
                      name = "api";
                    }
                  ];
                };
              };
            };
            mod = import ./nix/home-manager.nix {
              inherit pkgs;
              lib = pkgs.lib;
              config = fakeConfig;
            };
            _pkg = builtins.unsafeDiscardStringContext (builtins.readFile ./nix/package.nix);
            _ok = mod.options.programs.herd-team.enable != null && _pkg != "";
          in
          pkgs.runCommand "herd-team-hm-options" { } ''
            echo ${pkgs.lib.boolToString _ok} > $out
          '';

        checks.package = pkgs.herd-team;
      }
    )
    // {
      overlays.default = overlay;
      homeManagerModules.default = import ./nix/home-manager.nix;
      nixosModules.default = {
        imports = [ ./nix/nixos.nix ];
        nixpkgs.overlays = [ overlay ];
      };
    };
}
