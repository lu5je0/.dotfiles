{
  callPackage,
  lib,
  stdenv,
  panel ? callPackage ./rust.nix { },
}:
let
  platform = if stdenv.hostPlatform.isDarwin then ./darwin else ./linux;
in
callPackage platform {
  inherit panel;
  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [
      ./tsconfig.json
      (lib.fileset.difference platform (lib.fileset.maybeMissing (platform + "/node_modules")))
    ];
  };
}
