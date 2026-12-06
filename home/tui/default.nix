{ pkgs, ... }:

{
  imports = [
    ./pueue.nix
    ./tokei.nix
    ./zellij.nix
  ];

  home.packages = [
    pkgs.gh
  ];
}
