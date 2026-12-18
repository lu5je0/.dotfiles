{ ... }:

{
  imports = [
    (import ../../../modules/restic-home.nix {
      excludes = ./excludes.txt;
      hour = "03";
    })
  ];
}
