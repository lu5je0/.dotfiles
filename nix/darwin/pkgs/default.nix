{
  pkgs,
  inputs,
  commonPkgs ? import ../../common/pkgs { inherit pkgs; },
}:

commonPkgs
// {
  inherit (inputs.nix-darwin.packages.${pkgs.stdenv.hostPlatform.system}) darwin-rebuild;
}
