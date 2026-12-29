{
  buildGo126Module,
  fetchFromGitHub,
  kitty,
  lib,
  libxkbcommon,
  stdenv,
}:

let
  version = "0.51.1";
  src = fetchFromGitHub {
    owner = "lu5je0";
    repo = "kitty";
    rev = "fbcda1b215d063ab6a914b8353364ac9aa8d1b14";
    hash = "sha256-INIxRv+aIJagYxljGXEXG2SOlLh3JfXtV6UOgbSeoBs=";
  };
in
kitty.overrideAttrs (old: {
  pname = "kitty-lu5je0";
  inherit src version;

  goModules =
    (buildGo126Module {
      pname = "kitty-lu5je0-go-modules";
      inherit src version;
      vendorHash = "sha256-fur8v4/MaorI7oPgzAUOD3TLIu2dNi3zZY60dL1gUoY=";
    }).goModules;

  patches = builtins.filter (
    patch: !(lib.hasSuffix "libxkbcommon-runtime-path.patch" (toString patch))
  ) old.patches;

  postPatch =
    (old.postPatch or "")
    + lib.optionalString stdenv.hostPlatform.isLinux ''
      substituteInPlace kitty/key_names.py \
        --replace-fail "lib = ctypes.CDLL(f'libxkbcommon.so{suffix}')" \
          "lib = ctypes.CDLL('${lib.getLib libxkbcommon}/lib/libxkbcommon.so.0')"
    '';

  meta = old.meta // {
    description = "Kitty terminal with lu5je0's custom features";
    homepage = "https://github.com/lu5je0/kitty";
  };
})
