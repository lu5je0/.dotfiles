{
  pkgs,
  pkgsUnstable,
  inputs,
  ...
}:

let
  inherit
    (import ../common/packages.nix {
      inherit pkgs pkgsUnstable inputs;
    })
    commonPkgs
    commonSystemPackages
    commonUserPackages
    ;

  localPkgs = import ./pkgs {
    inherit
      pkgs
      pkgsUnstable
      inputs
      commonPkgs
      ;
  };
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
