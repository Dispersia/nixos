{
  config,
  pkgs,
  hostName,
  username,
  ...
}:
{
  imports = [
    ../../modules/darwin-system.nix
    ../../modules/comin-darwin.nix
  ];

  services.tailscale.enable = true;

  # Reach this Mac over the tailnet. Same hardening as the Mac Mini and servers.
  services.openssh = {
    enable = true;
    extraConfig = ''
      PasswordAuthentication no
      KbdInteractiveAuthentication no
      PermitRootLogin no
    '';
  };

  users.knownUsers = [ "${username}" ];
  users.users.${username} = {
    home = "/Users/${username}";
    uid = 504;
    shell = pkgs.nushell;

    # Same identities that can log in to the Mac Mini and home-server.
    openssh.authorizedKeys.keys = [
      "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABgQDdHpd3gl8yy7jn4YPArVSj6bBNwaSMs8aewIF2/rmSqKy7yVfXdND3wESZHqH5FV69pQrEHk6ANe6nKmIqG+bKQ3UjLCJh9X+g7Ox8ZZBN7uakHYtetF9KtX3+h6hUBUsBDQvqdJucsUHZAz5P0tv+Zm+GsUuAscAu0wF7ZSOXtSX1MgJ4N86YnFCmYZEQ8Uvn7QJqmIm+1/SkIQLoSb8W1ZE8pygvjPwEK8Jc2hTl7WsmQt/xAeaOqY5Rk6dJM3Np9Rh6XY3LZOBck6ZwsSvIzK4imzhnUItscgu8lVmNX7s4bMlQz95270Hyby5ZcoM3xPlzhnA4dR5Z+ve55g+aHLhc/wdem+N2slVBhigvo0pHfKsoc+qNjcvqiUcrEurhlMV14kwLWaNGZz67qw9G2zt/SM+/RRVjvpHzvslXf85+dTJz9fP3XE3Cs6uGUW6tAhbIfsCbZ7V9tCnElGEyEd5ldpvYUPCsUby1nUvp3hI0ogioHQ20XFx6ufQrDas= dispe@desktop"
      "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABgQDvZJllZzaxzzsigwwN4UdTfrb3xDkZuZY9n2H13XawBXi88bRrHLfFiSOoJjJAbm166lNoaFoewf4cw4xGZNj/1UCPQlHEzFZTe3TiNooOuB5qrPe6mhDVx97QyDVC1ZBmO+WgDnJXx6V6DfAsROzswu4410uIswk+5gommpG4aro00yrdoABtCdaUpwWLdO6iU8nzVFoa3J6+nIuOx4IFWNepM/2FqFbHtJ4SxpH9ZzeHl26d+RG2L0kD7YKSBxS1eP6ayLqCMKaCqqOPUN+kUxqA9GkJGXi57LYR+uY5Ftzh5WP+Fm8dAKz3yQfLaycvaOx6noor6Hhbh1I3234w3O3SJGNbRTPcAAjbRfeVNjFU8/xuHGnq1haLMUq1Zact5UYtwJ9JGIf7fNQ4/w7qho3xyhIRqdeq3uLdpe90zd0PA70oH3aQK46spB9pIXe2dYfd+HK3QtLcDrB/vlwTqfjQnjmEJijMlTnY5pVH4gzlBVWdztMn6i+0jAsTRD8= dispe@Aarons-Mac-Mini.local"
      "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABgQDKOu9pikyjyjR3/Tye9Kc8bX94n2l9kpRZwin9bp/Z36no0CXYzyTiBLRd/dkMafkfITGeDHA1lenqGt7ZDBAQufW8c82Zf+w6fVHULv63Vk64Vm1Cpnpx6FLW3xd3DiEqK0zQc3OKG9gIWJgKzghly0G/ER9SU32o9+lM2GLniehUTRG0F+5G4RYS3lmdO9OUfkxTisT8xE0VPrhaLa0mu4fDPPRjRgRIas1+C9nu+00hlQloouVOoluHEIIVvAK26gy7Tyusk/MVVuU0Fw1w9Xk20AiOTyqyXcnQzYvAFqWVN24eA/zLGUpXEhf/5o3aAl6797V/Bei7T7Nu9uSCcv8weDqY5O64gt8gkI0z3qPM0dth6IOkwXO0p5Etyev11nayzC8G7/BX3LaSTW3wv8xKr67M7AixaayxEiIWv28DT44z/tFzDCQvBZFcElsaI7F0+BZxKc4wd4+k9iNjGiXcab+zscW3bODCumivJawHoMXUIsdlHc0/IMY7Ctk= dispe@home-server"
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIK3l1mK1GwXy63qvLCikygZSm+Sgvfv4MJcdIcmFPFR8 dispersias@gmail.com"
    ];
  };

  system.primaryUser = username;

  homebrew.enable = false;

  system.stateVersion = 6;
}
