{
  pkgs,
  pkgsUnstable,
  inputs,
  commonPkgs ? import ../../common/pkgs { inherit pkgs inputs; },
}:

commonPkgs
// {
  inherit (inputs.nix-darwin.packages.${pkgs.stdenv.hostPlatform.system}) darwin-rebuild;
}
