{ gnomeExtensions }:

gnomeExtensions.dash-to-dock.overrideAttrs (oldAttrs: {
  patches = (oldAttrs.patches or [ ]) ++ [ ./preserve-icons-on-remap.patch ];
})
