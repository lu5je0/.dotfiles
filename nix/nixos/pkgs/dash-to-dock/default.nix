{ gnomeExtensions }:

gnomeExtensions.dash-to-dock.overrideAttrs (oldAttrs: {
  patches = (oldAttrs.patches or [ ]) ++ [
    ./preserve-icons-on-remap.patch
    ./activate-wine-tray.patch
    ./hide-in-overview.patch
  ];
})
