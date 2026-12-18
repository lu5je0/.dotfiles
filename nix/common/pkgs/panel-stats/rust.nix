{
  lib,
  rustPlatform,
  pkg-config,
  stdenv,
  makeWrapper,
  fontconfig,
  freetype,
  libxkbcommon,
  libxcb,
  vulkan-loader,
  wayland,
  iw,
}:
let
  linux = stdenv.hostPlatform.isLinux;
  libraries = [
    fontconfig
    freetype
    libxkbcommon
    libxcb
    vulkan-loader
    wayland
  ];
  manifest = lib.fileset.unions [
    ./Cargo.toml
    ./Cargo.lock
  ];
  common = {
    version = "0.1.0";
    cargoLock.lockFile = ./Cargo.lock;
    nativeBuildInputs = [
      pkg-config
      makeWrapper
    ]
    ++ lib.optionals stdenv.hostPlatform.isDarwin [ rustPlatform.bindgenHook ];
    buildInputs = lib.optionals linux libraries;
  };

  # Only the manifest and build environment affect third-party crates. Keep
  # the application's source, icons and Objective-C bridge out of this input.
  dependencies = rustPlatform.buildRustPackage (
    common
    // {
      pname = "panel-stats-dependencies";
      src = lib.fileset.toSource {
        root = ./.;
        fileset = manifest;
      };
      postPatch = ''
        mkdir src
        echo 'fn main() {}' > src/main.rs
      '';
      doCheck = false;
      installPhase = ''
        cargo clean --offline --release --target ${stdenv.hostPlatform.rust.rustcTarget} --package panel-stats-gpui
        test ! -e target/${stdenv.hostPlatform.rust.rustcTarget}/release/panel-stats-gpui
        mv target "$out"
      '';
      dontFixup = true;
    }
  );
in
rustPlatform.buildRustPackage (
  common
  // {
    pname = "panel-stats-gpui";
    src = lib.fileset.toSource {
      root = ./.;
      fileset = lib.fileset.unions [
        (
          if linux then
            lib.fileset.difference ./src (
              lib.fileset.unions [
                ./src/mac
                ./src/macos.rs
              ]
            )
          else
            ./src
        )
        ./build.rs
        manifest
        ./shared/icons
      ];
    };
    preBuild = ''
      cp -a --reflink=auto "${dependencies}/." target
      # The vendor hook copies sources with fresh mtimes. Restore the cached
      # outputs with a single newer timestamp to keep Cargo fingerprints valid.
      touch target
      find target -exec touch -h -r target {} +
      chmod -R u+w target
    '';
    postFixup = lib.optionalString linux ''
      wrapProgram "$out/bin/panel-stats-gpui" \
        --prefix LD_LIBRARY_PATH : "${lib.makeLibraryPath libraries}" \
        --prefix PATH : "${lib.makeBinPath [ iw ]}"
    '';
    meta.platforms = lib.platforms.linux ++ lib.platforms.darwin;
  }
)
