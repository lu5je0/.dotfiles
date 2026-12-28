{ flake, stdenv }:
flake.packages.${stdenv.hostPlatform.system}.pico
