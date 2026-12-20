{
  pkgs,
  pkgsUnstable,
  inputs,
  ...
}:

let
  commonPkgs = import ../common/pkgs { inherit pkgs inputs; };
  localPkgs = import ./pkgs {
    inherit
      pkgs
      pkgsUnstable
      inputs
      commonPkgs
      ;
  };

  inherit
    (import ../common/packages.nix {
      inherit pkgs pkgsUnstable commonPkgs;
    })
    commonSystemPackages
    commonUserPackages
    ;
in
{
  _module.args.localPkgs = localPkgs;

  environment.systemPackages =
    commonSystemPackages
    ++ (with pkgs; [
      bubblewrap
      clang
      iw
      net-tools
    ]);

  users.users.lu5je0.packages = commonUserPackages ++ [
    localPkgs.btop
  ];
}
