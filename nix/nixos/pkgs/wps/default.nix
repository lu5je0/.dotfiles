{
  makeWrapper,
  shared-mime-info,
  symlinkJoin,
  wpsoffice-cn,
}:

symlinkJoin {
  name = "wpsoffice-cn-${wpsoffice-cn.version}";
  paths = [ wpsoffice-cn ];
  nativeBuildInputs = [
    makeWrapper
    shared-mime-info
  ];

  postBuild = ''
    for program in wps et wpp wpspdf; do
      rm "$out/bin/$program"
      makeWrapper "${wpsoffice-cn}/bin/$program" "$out/bin/$program" \
        --set-default FONTCONFIG_FILE "${./fonts.conf}"
    done

    # Nix 用户 profile 不会编译 MIME 数据库。Office 文档后缀需要优先匹配 WPS 的类型才会显示它的图标。
    mimeDir="$out/share/mime"
    rm "$mimeDir/packages/custom-wps-office.xml"
    sed -E 's/(<glob pattern="\*\.(doc[xm]?|dot[xm]?|xls[xm]?|xlt[xm]?|ppt[xm]?|pot[xm]?|pps[xm]?|wps)")\s*\/>/\1 weight="100"\/>/' \
      "${wpsoffice-cn}/share/mime/packages/custom-wps-office.xml" \
      > "$mimeDir/packages/custom-wps-office.xml"
    XDG_DATA_DIRS="$out/share" update-mime-database "$mimeDir"
  '';

  inherit (wpsoffice-cn) meta;
}
