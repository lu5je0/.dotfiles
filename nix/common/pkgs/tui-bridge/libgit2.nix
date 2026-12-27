{ fetchFromGitHub, libgit2 }:
let
  info = builtins.fromTOML (builtins.readFile ../../../../module/tui-bridge/prompt/build.info);
in
# GitStatus 使用 romkatv 分支特有的索引和仓库 API。
libgit2.overrideAttrs (old: {
  pname = "romkatv_libgit2";
  src = fetchFromGitHub {
    owner = "romkatv";
    repo = "libgit2";
    rev = info.libgit2_version;
    hash = "sha256-Bm3Gj9+AhNQMvkIqdrTkK5D9vrZ1qq6CS8Wrn9kfKiw=";
  };
  patches = [ ];
  cmakeFlags = old.cmakeFlags ++ [
    "-DBUILD_CLAR=OFF"
    "-DBUILD_SHARED_LIBS=OFF"
    "-DREGEX_BACKEND=builtin"
    "-DUSE_GSSAPI=OFF"
    "-DUSE_HTTPS=OFF"
    "-DUSE_HTTP_PARSER=builtin"
    "-DUSE_NTLMCLIENT=OFF"
    "-DUSE_SSH=OFF"
    "-DZERO_NSEC=ON"
  ];
  # 分支不包含上游 libgit2 的完整测试套件。
  doCheck = false;
})
