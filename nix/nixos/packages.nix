{
  pkgs,
  pkgsUnstable,
  inputs,
  ...
}:

let
  commonPkgs = import ../common/pkgs { inherit pkgs inputs; };
  localPackages = import ./pkgs {
    inherit
      pkgs
      pkgsUnstable
      inputs
      commonPkgs
      ;
  };
  common = import ../common/packages.nix { inherit pkgs pkgsUnstable commonPkgs; };
in
{
  _module.args.localPackages = localPackages;

  environment.systemPackages =
    common.systemPackages
    ++ (with pkgs; [
      bubblewrap
      clang
      iw
      net-tools
    ]);

  users.users.lu5je0.packages = common.userPackages ++ [
    localPackages.btop
  ];
}
