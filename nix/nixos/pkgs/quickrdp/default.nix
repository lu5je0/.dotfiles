{
  lib,
  stdenvNoCC,
  fetchFromGitHub,
  python3,
  gobject-introspection,
  wrapGAppsHook3,
  gtk3,
  libsecret,
  freerdp,
  coreutils,
  makeDesktopItem,
  copyDesktopItems,
}:

let
  python = python3.withPackages (ps: [ ps.pygobject3 ]);
  defaultArgs = "+f +dynamic-resolution /size:3840x2160 /scale-desktop:175 /scale-device:100 /clipboard:files-to:off";
in
stdenvNoCC.mkDerivation {
  pname = "quickrdp";
  version = "0.1.0";

  src = fetchFromGitHub {
    owner = "yonie";
    repo = "quickrdp";
    rev = "48e2eceec806fa1fe5c1d0e80214ddc80147e59d";
    hash = "sha256-I0vMZsbUj5XvQ3Ab6SLirCXvkI/yRd9u3CGwI1Ff6Tc=";
  };

  nativeBuildInputs = [
    copyDesktopItems
    gobject-introspection
    wrapGAppsHook3
  ];
  buildInputs = [
    python
    gtk3
    libsecret
  ];

  desktopItems = [
    (makeDesktopItem {
      name = "quickrdp";
      desktopName = "QuickRDP";
      exec = "quickrdp";
      icon = "quickrdp";
      categories = [
        "Network"
        "RemoteAccess"
        "GTK"
      ];
      keywords = [
        "RDP"
        "FreeRDP"
        "远程桌面"
      ];
    })
  ];

  doCheck = true;
  checkPhase = ''
    runHook preCheck
    ${python.interpreter} -m unittest discover -s tests
    runHook postCheck
  '';

  installPhase = ''
    runHook preInstall
    install -Dm755 quickrdp.py "$out/bin/quickrdp"
    install -Dm644 ${./quickrdp.svg} "$out/share/icons/hicolor/scalable/apps/quickrdp.svg"
    # 只替换新建连接的默认选项，保留每台主机的自定义参数。
    substituteInPlace "$out/bin/quickrdp" \
      --replace-fail '#!/usr/bin/env python3' '#!${python.interpreter}' \
      --replace-fail 'self.window = Gtk.Window(title=APP_NAME)' 'self.window = Gtk.Window(title=APP_NAME, icon_name=APP_ID)' \
      --replace-fail 'DEFAULT_ARGS = "/dynamic-resolution /gfx:AVC444 /network:lan +clipboard +auto-reconnect"' \
                     'DEFAULT_ARGS = "${defaultArgs}"'
    runHook postInstall
  '';

  preFixup = ''
    gappsWrapperArgs+=(
      --prefix PATH : ${
        lib.makeBinPath [
          freerdp
          coreutils
        ]
      }
      --set-default GDK_BACKEND wayland
      --set-default SDL_VIDEO_DRIVER wayland
    )
  '';

  meta = {
    description = "GNOME launcher for FreeRDP's SDL client";
    homepage = "https://github.com/yonie/quickrdp";
    license = lib.licenses.mit;
    mainProgram = "quickrdp";
    platforms = lib.platforms.linux;
  };
}
