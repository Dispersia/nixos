# Shared host <-> guest port numbers. Imported by both the NixOS guest and the
# nix-darwin host module so the vzvm forwards and guest sockets cannot drift.
{ lib }:
{
  apiHostPort = 16443;
  sshHostPort = 12222;
  httpHostPort = 18080;

  apiVsockPort = 16443;
  httpVsockPort = 18080;

  apiForward = {
    host.address = "127.0.0.1";
    host.port = 16443;
    guest.port = 16443;
  };
  sshForward = {
    host.address = "127.0.0.1";
    host.port = 12222;
    guest.port = 22;
  };
  httpForward = {
    host.address = "127.0.0.1";
    host.port = 18080;
    guest.port = 18080;
  };
}
