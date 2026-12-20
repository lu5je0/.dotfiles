{
  pkgs,
  inputs,
  commonPkgs,
}:

commonPkgs
// {
  inherit (inputs.nix-darwin.packages.${pkgs.stdenv.hostPlatform.system}) darwin-rebuild;
}
