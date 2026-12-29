{ ... }:
{
  programs.chromium.commandLineArgs = [
    "--enable-unsafe-webgpu"
    "--enable-features=AcceleratedVideoDecodeLinuxGL,AcceleratedVideoEncoder,WaylandWindowDecorations,Vulkan"
  ];

  imports = [
    ../cli

    ../development/android
    ../development/arduino
    #../development/bambu-studio
    ../development/blender
    ../development/claude
    ../development/git
    ../development/kicad
    ../development/kubectl
    ../development/neovim
    ../development/node
    ../development/open-design
    ../development/opencode
    ../development/postgresql
    ../development/postman
    ../development/unityhub

    ../environment/alacritty
    ../environment/brave
    ../environment/fcitx5
    ../environment/gpg
    ../environment/gtk
    ../environment/kde
    ../environment/qbittorrent
    ../environment/yazi
    ../environment/zellij

    ../language/anki

    ../shell/carapace
    ../shell/direnv
    ../shell/nushell
    ../shell/starship

    ../gaming
  ];
}
