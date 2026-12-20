{
  pkgs,
  pkgsUnstable,
  inputs,
  ...
}:

let
  localPkgs = import ./pkgs { inherit pkgs pkgsUnstable inputs; };

  inherit
    (import ../common/packages.nix {
      inherit pkgs pkgsUnstable localPkgs;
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
