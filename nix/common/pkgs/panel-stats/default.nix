{
  callPackage,
  lib,
  stdenv,
}:

let
  platform = if stdenv.hostPlatform.isDarwin then ./darwin else ./linux;
in
callPackage platform {
  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [
      ./shared
      platform
    ];
  };
}
