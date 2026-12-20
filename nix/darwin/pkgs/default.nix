{ pkgs, inputs }:

let
  commonPkgs = import ../../common/pkgs { inherit pkgs inputs; };
in
commonPkgs
// {
  inherit (inputs.nix-darwin.packages.${pkgs.stdenv.hostPlatform.system}) darwin-rebuild;
}
