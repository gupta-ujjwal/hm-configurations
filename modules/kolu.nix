{ config, pkgs, lib, kolu, system, ... }:

{
  imports = [ kolu.homeManagerModules.default ];

  services.kolu = {
    enable = true;
    package = kolu.packages.${system}.default;
    # Unauthenticated web terminal: localhost only. Reach it remotely via an SSH
    # tunnel (modules/sshd.nix): ssh -N -L 7681:localhost:7681 <user>@<host>
    host = "127.0.0.1";
    port = 7681;
  };
}
