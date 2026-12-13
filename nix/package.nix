{
  lib,
  stdenvNoCC,
  makeWrapper,
  bash,
  jq,
  git,
  gh,
  opencode,
  claude-code,
  codex,
  grok-cli,
  antigravity-cli,
}:

stdenvNoCC.mkDerivation {
  pname = "herd-team";
  version = "0.1.0";

  src = ../.;

  nativeBuildInputs = [ makeWrapper ];

  installPhase = ''
    runHook preInstall
    mkdir -p $out/bin $out/share/herd-team
    cp -R bin lib prompts templates skills team.conf examples rules memory $out/share/herd-team/
    chmod +x $out/share/herd-team/bin/herd-team
    makeWrapper $out/share/herd-team/bin/herd-team $out/bin/ht \
      --prefix PATH : ${
        lib.makeBinPath [
          bash
          jq
          git
          gh
          opencode
          claude-code
          codex
          grok-cli
          antigravity-cli
        ]
      } \
      --set HERD_TEAM_ROOT $out/share/herd-team \
      --set HERD_TEAM_TEMPLATES $out/share/herd-team/templates \
      --set HERD_TEAM_PROMPTS $out/share/herd-team/prompts \
      --set OPENCODE_CLAUDE_PATH ${lib.getExe claude-code}
    ln -s ht $out/bin/herd-team
    runHook postInstall
  '';

  meta = with lib; {
    description = "Multi-agent feature pipeline on herdr";
    license = licenses.asl20;
    platforms = platforms.unix;
    mainProgram = "ht";
  };
}
