{
  gnome-remote-desktop,
  fetchurl,
  runCommandCC,
  pkg-config,
  pkgs,
  glib,
  systemdLibs,
  pam,
}:

let
  # GDM 51.2 的远程登录需要 GNOME Remote Desktop 51.1 提供的授权规则。
  base =
    if gnome-remote-desktop.version == "51.0" then
      gnome-remote-desktop.overrideAttrs (
        final: _old: {
          version = "51.1";
          src = fetchurl {
            url = "https://download.gnome.org/sources/gnome-remote-desktop/51/gnome-remote-desktop-${final.version}.tar.xz";
            hash = "sha256-PxRElIGEWQ6Xd+XjLahZf+16CFAfYwFVh7TboeUj+9U=";
          };
        }
      )
    else
      gnome-remote-desktop;
in
# GNOME 的 overlay 已经替换系统包，localPkgs 复用它，避免重复应用补丁。
if builtins.elem ./single-port.patch (base.patches or [ ]) then
  base
else
  base.overrideAttrs (
    final: old: {
      patches = (old.patches or [ ]) ++ [
        ./single-port.patch
        ./pam-login.patch
      ];
      buildInputs = old.buildInputs ++ [ pam ];
      postPatch = (old.postPatch or "") + ''
        cp ${./single-port.h} src/single-port.h
        cp ${./pam-login.h} src/pam-login.h
        cp ${./rdp-pam.c} src/rdp-pam.c
        substituteInPlace data/gnome-remote-desktop-system.service.in \
          --replace-fail 'daemon --system' 'daemon --system --rdp-port=3389'
      '';

      postBuild = (old.postBuild or "") + ''
        $CC -Wall -Werror ../src/rdp-pam.c -o rdp-pam -lpam -lsystemd
        $CC -Wall -Werror -DENROLL -I. ../src/rdp-pam.c -o rdp-enroll -lpam \
          $(pkg-config --cflags --libs gio-unix-2.0 winpr3)
      '';

      postInstall = (old.postInstall or "") + ''
        install -Dm755 rdp-pam rdp-enroll -t "$out/libexec"
      '';

      passthru = old.passthru // {
        tests.pam-login = import ./test-login.nix {
          inherit pkgs;
          package = final.finalPackage;
        };
        tests.single-port =
          runCommandCC "gnome-rdp-share-test"
            {
              nativeBuildInputs = [ pkg-config ];
              buildInputs = [
                glib
                systemdLibs
              ];
            }
            ''
              cp ${./single-port.h} single-port.h
              cp ${./pam-login.h} pam-login.h
              $CC -Wall -Werror -I. ${./test.c} $(pkg-config --cflags --libs gio-unix-2.0 libsystemd) -o "$out"
              timeout 10 "$out"
            '';
      };
    }
  )
