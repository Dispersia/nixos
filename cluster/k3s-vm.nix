# NixOS guest configuration for the Mac mini's k3s node.
#
# The root filesystem is a tmpfs (vz-vm); the virtio data disk is mounted at
# /nix and carries the writable Nix store overlay AND all persistent cluster
# state: k3s' data dir and the hostPath volumes backing the app databases live
# under /nix/var/lib, so they survive VM and Mac reboots.
{ config, lib, pkgs, inputs, ... }:
let
  shuttle = import ./shuttle.nix { inherit lib; };
in
{
  networking.hostName = "k3s";
  system.stateVersion = "26.11";

  # Single-purpose appliance: no firewall inside the VZNAT network, no docs.
  networking.firewall.enable = false;
  documentation.enable = false;
  services.openssh.enable = true;
  # rsync lets the host-side sync seed app data volumes over SSH; gnutar is
  # handy for debugging those transfers from the host.
  environment.systemPackages = [
    pkgs.rsync
    pkgs.gnutar
  ];

  # docs: sshd receives the host public key through the virtiofs share. The
  # host writes it before starting the VM; StrictModes is off because the
  # virtiofs mount is not owned by root in the way sshd expects.
  services.openssh.settings = {
    PermitRootLogin = "prohibit-password";
    PasswordAuthentication = false;
    KbdInteractiveAuthentication = false;
    StrictModes = false;
  };
  services.openssh.authorizedKeysFiles = lib.mkForce [ "/run/k3s-host/authorized_keys" ];

  virtualisation = {
    host.pkgs = inputs.nixpkgs.legacyPackages.aarch64-darwin;
    memorySize = 4096;
    cores = 4;
    diskSize = 20480;
    writableStore = true;
    writableStoreUseTmpfs = false;

    vz = {
      rosetta.enable = false;
      console = "file";
      consoleLog = "/var/log/k3s-vm-console.log";
      diskImage = "./k3s-data.img";
      idleTimeout = null;
      forwardPorts = [
        shuttle.apiForward
        shuttle.sshForward
        shuttle.httpForward
      ];
    };

    # The host-side directory is created by the darwin module's activation
    # script. The guest writes kubeconfig there and reads authorized_keys.
    sharedDirectories.k3s-host = {
      source = "/var/lib/k3s-vm/share";
      target = "/run/k3s-host";
    };
  };

  boot.kernelModules = [
    "overlay"
    "br_netfilter"
    "vxlan"
  ];
  boot.kernel.sysctl = {
    "net.ipv4.ip_forward" = 1;
    "net.bridge.bridge-nf-call-iptables" = 1;
    "net.bridge.bridge-nf-call-ip6tables" = 1;
  };

  # Persistent locations on the virtio data disk (mounted at /nix).
  systemd.tmpfiles.rules = [
    "d /nix/var/lib/rancher 0755 root root -"
    "d /nix/var/lib/rancher/k3s 0755 root root -"
    "d /nix/var/lib/k3s-volumes 0755 root root -"
  ];

  services.k3s = {
    enable = true;
    role = "server";
    extraFlags = [
      "--data-dir=/nix/var/lib/rancher/k3s"
      "--write-kubeconfig-mode=0600"
      "--tls-san=127.0.0.1"
    ];
  };

  # K3s' data dir is on the persistent disk, but the NixOS module expects
  # /var/lib/rancher/k3s for auto-deployed manifests. Everything in the
  # cluster is applied by the host-side sync script, so no manifests live there.
  systemd.services.k3s-kubeconfig-share = {
    description = "Publish kubeconfig to the host virtiofs share";
    after = [ "k3s.service" ];
    requires = [ "k3s.service" ];
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    script = ''
      set -eu
      mkdir -p /run/k3s-host
      for _ in $(seq 1 300); do
        if [ -s /etc/rancher/k3s/k3s.yaml ]; then break; fi
        sleep 2
      done
      if [ ! -s /etc/rancher/k3s/k3s.yaml ]; then
        echo "k3s did not write /etc/rancher/k3s/k3s.yaml" >&2
        exit 1
      fi
      umask 077
      cp /etc/rancher/k3s/k3s.yaml /run/k3s-host/kubeconfig.tmp
      mv /run/k3s-host/kubeconfig.tmp /run/k3s-host/kubeconfig
    '';
  };

  # vsock TCP forwarders: host loopback ports are spliced by vzvm to these
  # vsock ports, and systemd-socket-proxyd connects them to the guest's TCP
  # listeners. SSH uses systemd-ssh-generator's own vsock:22 socket.
  systemd.sockets = {
    k3s-api-vsock = {
      wantedBy = [ "sockets.target" ];
      listenStreams = [ "vsock::${toString shuttle.apiVsockPort}" ];
      socketConfig.Backlog = 128;
    };
    k3s-http-vsock = {
      wantedBy = [ "sockets.target" ];
      listenStreams = [ "vsock::${toString shuttle.httpVsockPort}" ];
      socketConfig.Backlog = 128;
    };
  };
  systemd.services = {
    k3s-api-vsock = {
      description = "Proxy vsock API connections to k3s";
      requires = [ "k3s-api-vsock.socket" ];
      serviceConfig = {
        ExecStart = "${config.systemd.package}/lib/systemd/systemd-socket-proxyd 127.0.0.1:6443";
      };
    };
    k3s-http-vsock = {
      description = "Proxy vsock HTTP connections to Traefik";
      requires = [ "k3s-http-vsock.socket" ];
      serviceConfig = {
        ExecStart = "${config.systemd.package}/lib/systemd/systemd-socket-proxyd 127.0.0.1:80";
      };
    };
  };
}
