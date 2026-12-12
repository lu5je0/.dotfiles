{ pkgs }:

let
  # 25 × 166.7% 对应 42px。Steam 自带的 libXcursor 在 36 和 48 之间会选 36。
  cursors =
    pkgs.runCommand "steam-adwaita-cursors"
      {
        nativeBuildInputs = [
          pkgs.librsvg
          (pkgs.python3.withPackages (ps: [ ps.pillow ]))
        ];
      }
      ''
        tar -xf ${pkgs.gnome-shell.src} --strip-components=1 --wildcards '*/data/cursor-theme/*'
        python ${./add-cursor-size.py} \
          ${pkgs.adwaita-icon-theme}/share/icons/Adwaita/cursors \
          data/cursor-theme/icons/Adwaita/cursors_scalable \
          "$out/share/icons/Adwaita/cursors"
      '';
  cursorPath = "${cursors}/share/icons";
in
{
  inherit cursorPath;
  package = pkgs.steam.override {
    extraProfile = ''
      case ":$XCURSOR_PATH:" in
        *:${cursorPath}:*) ;;
        *) export XCURSOR_PATH="${cursorPath}''${XCURSOR_PATH:+:$XCURSOR_PATH}" ;;
      esac
    '';
  };
}
