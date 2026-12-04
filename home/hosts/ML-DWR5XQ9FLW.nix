{ ... }:
{
  imports = [
    ../cli

    ../development/claude
    ../development/git
    ../development/neovim
    ../development/opencode

    ../environment/alacritty
    ../environment/brave
    ../environment/discord
    ../environment/gpg
    ../environment/yazi
    ../environment/zellij

    ../shell/carapace
    ../shell/direnv
    ../shell/nushell
    ../shell/starship
  ];

  # macOS "App Management" (TCC) cannot be granted to the comin deploy daemon,
  # so Home Manager's copyApps mode fails every activation under comin and runs
  # `tccutil reset SystemPolicyAppBundles`, wiping the permission given to
  # Alacritty. Symlinking the apps needs no TCC permission. Same as the Mac Mini.
  targets.darwin = {
    copyApps.enable = false;
    linkApps.enable = true;
  };
}
