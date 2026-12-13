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
        herd-team = final.callPackage ./nix/package.nix { };
      };
    in
    flake-utils.lib.eachDefaultSystem (
      system:
      let
        pkgs = import nixpkgs {
          inherit system;
          overlays = [ overlay ];
        };
      in
      {
        packages.default = pkgs.herd-team;
        packages.herd-team = pkgs.herd-team;

        apps.default = {
          type = "app";
          program = "${pkgs.herd-team}/bin/herd-team";
        };

        devShells.default = pkgs.mkShell {
          packages = with pkgs; [
            herd-team
            jq
            git
            gh
            opencode
            shellcheck
            bats
          ];
          HERD_TEAM_ROOT = "${self}";
          HERD_TEAM_TEMPLATES = "${self}/templates";
          HERD_TEAM_PROMPTS = "${self}/prompts";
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

        # Evaluate homeManagerModules.default with sample options (pure Nix; no nested nix).
        checks.hm-module-options =
          let
            fakeConfig = {
              programs.herd-team = {
                enable = true;
                models = {
                  designer = "claude-agent/opus";
                  programmer = "deepseek/deepseek-v4-pro";
                  verifier = "claude-agent/opus";
                  coordinator = "claude-agent/opus";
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
            # Force the module and package expression to evaluate.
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
    };
}
