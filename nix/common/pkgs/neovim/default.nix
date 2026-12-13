{
  lib,
  stdenvNoCC,
  fetchurl,
  autoPatchelfHook,
  libgcc,
}:

let
  inherit (stdenvNoCC) hostPlatform;
  releases = {
    aarch64-darwin = {
      name = "nvim-macos-arm64";
      hash = "sha256-5zcMUw0JPw4wkftJoCUfVBv6LcrcCfOazHhSHg8BHEc=";
    };
    aarch64-linux = {
      name = "nvim-linux-arm64";
      hash = "sha256-K3AI9/fb95S12emiFCLWKbTkbfmJVLZ+yh4HAMIfmLg=";
    };
    x86_64-linux = {
      name = "nvim-linux-x86_64";
      hash = "sha256-xXKfcvThkotamGI39rngdRRxckc0OJw9YRDauFeoBaA=";
    };
  };
  release = releases.${hostPlatform.system};
in
stdenvNoCC.mkDerivation (finalAttrs: {
  pname = "neovim";
  version = "0.13.0";

  src = fetchurl {
    url = "https://github.com/neovim/neovim/releases/download/v${finalAttrs.version}/${release.name}.tar.gz";
    inherit (release) hash;
  };

  nativeBuildInputs = lib.optionals hostPlatform.isLinux [ autoPatchelfHook ];
  buildInputs = lib.optionals hostPlatform.isLinux [ libgcc ];
  dontFixup = hostPlatform.isDarwin;
  dontStrip = true;

  installPhase = ''
    runHook preInstall
    mkdir -p "$out"
    cp -R bin lib share "$out/"
    runHook postInstall
  '';

  doInstallCheck = true;
  installCheckPhase = ''
    export HOME="$TMPDIR"
    "$out/bin/nvim" --version | grep -Fx "NVIM v${finalAttrs.version}"
    echo 'assert(vim.treesitter.language.add("lua"))' | "$out/bin/nvim" -u NONE -i NONE -l -
  '';

  meta = {
    description = "Official Neovim release binaries";
    homepage = "https://neovim.io";
    license = with lib.licenses; [
      asl20
      vim
    ];
    mainProgram = "nvim";
    platforms = builtins.attrNames releases;
  };
})
