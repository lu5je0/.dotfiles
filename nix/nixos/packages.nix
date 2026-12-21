{
  inputs,
  pkgs,
  pkgsUnstable,
  ...
}:

let
  packages = import ../common/packages.nix ./pkgs {
    inherit pkgs pkgsUnstable inputs;
  };
  inherit (packages) localPkgs commonSystemPackages commonUserPackages;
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
