{
  buildGo126Module,
  fetchFromGitHub,
  lib,
}:

buildGo126Module (finalAttrs: {
  pname = "trzsz-go";
  version = "1.2.1";

  src = fetchFromGitHub {
    owner = "trzsz";
    repo = "trzsz-go";
    tag = "v${finalAttrs.version}";
    hash = "sha256-H5EhMDXmqln+daWoO2zSybj8NvyLhCow/eMRLK0Se5M=";
  };

  vendorHash = "sha256-dPJq/mygUX67APLQeEsuh6LIqzwfabsSwqthEkFM3ag=";

  subPackages = [
    "cmd/trz"
    "cmd/tsz"
    "cmd/trzsz"
  ];

  env.CGO_ENABLED = 0;
  dontPatchELF = true;
  ldflags = [
    "-s"
    "-w"
  ];

  meta = {
    description = "File transfer tools for SSH terminals with tmux support";
    homepage = "https://github.com/trzsz/trzsz-go";
    changelog = "https://github.com/trzsz/trzsz-go/releases/tag/${finalAttrs.src.tag}";
    license = lib.licenses.mit;
    mainProgram = "trz";
    platforms = lib.platforms.linux ++ lib.platforms.darwin;
  };
})
