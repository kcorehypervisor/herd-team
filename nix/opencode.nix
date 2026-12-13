{
  lib,
  stdenvNoCC,
  fetchurl,
}:

# Official bun binary. nixpkgs often lags; Claude Agent needs >= 2.5.1.
# patchelf breaks it — install the release tarball as-is.
stdenvNoCC.mkDerivation (finalAttrs: {
  pname = "opencode";
  version = "2.5.1";

  src = fetchurl {
    url = "https://github.com/anomalyco/opencode/releases/download/v${finalAttrs.version}/opencode-linux-x64.tar.gz";
    sha256 = "1vqx55j7p1kgp29d7bxgd57h8lk907ybbxd18bm9h731vsrrzys4";
  };

  dontUnpack = true;
  dontStrip = true;
  dontPatchELF = true;

  installPhase = ''
    runHook preInstall
    mkdir -p $out/bin
    tar -xzf $src -C $out/bin
    chmod 755 $out/bin/opencode
    runHook postInstall
  '';

  meta = {
    description = "AI coding agent (pinned for Claude Agent)";
    homepage = "https://github.com/anomalyco/opencode";
    license = lib.licenses.mit;
    mainProgram = "opencode";
    platforms = [ "x86_64-linux" ];
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
  };
})
