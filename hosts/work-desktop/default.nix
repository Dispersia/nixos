{
  config,
  lib,
  pkgs,
  hostName,
  ...
}:
{
  imports = [
    ../../modules/system.nix
    ../../modules/comin.nix
    ../../modules/tailscale.nix
    ../../modules/okta-verify
    ../../modules/paseo.nix

    ./hardware-configuration.nix
  ];

  boot.loader = {
    systemd-boot.enable = true;
    efi.canTouchEfiVariables = true;
  };

  boot.kernelPackages = pkgs.linuxPackages_latest;
  boot.kernelParams = [ "nvidia-drm.modeset=1" ];

  hardware.nvidia = {
    modesetting.enable = true;
    open = true;
    powerManagement.enable = true;
    package = config.boot.kernelPackages.nvidiaPackages.stable;
  };

  services.xserver.videoDrivers = [ "nvidia" ];

  services.displayManager.sddm = {
    enable = lib.mkForce true;
    wayland.enable = true;
  };

  environment.sessionVariables = {
    GBM_BACKEND = "nvidia-drm";
    __GLX_VENDOR_LIBRARY_NAME = "nvidia";
  };

  networking.hostName = hostName;
  networking.networkmanager.enable = true;

  services.udev.extraRules = ''
    ACTION=="add", SUBSYSTEM=="usb", ATTR{bDeviceClass}=="09", ATTR{power/wakeup}="enabled"
  '';

  # Always-on machine: KDE PowerDevil was suspending it after idle. Disabling
  # the sleep targets makes logind refuse every suspend/hibernate request, so
  # idle only locks the screen and the box (paseo, tailscale, ssh) stays up.
  systemd.targets = {
    sleep.enable = false;
    suspend.enable = false;
    hibernate.enable = false;
    hybrid-sleep.enable = false;
  };

  environment.systemPackages = [ pkgs.google-chrome ];

  hardware.bluetooth = {
    enable = true;
    powerOnBoot = true;
  };

  # Paseo: self-hosted daemon and web UI for coding agents on :6767. The firewall
  # only trusts the tailscale interface, so it is tailnet-only. The daemon
  # password is generated on first start in ~/.config/paseo-password.
  services.paseo = {
    enable = true;
    user = "dispe";
  };

  system.stateVersion = "26.11";
}
