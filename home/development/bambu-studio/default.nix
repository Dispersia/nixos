{ pkgs, config, lib, ... }:
let
  pname = "bambu-studio";
  version = "02.07.01.57";

  src = pkgs.fetchurl {
    url = "https://github.com/bambulab/BambuStudio/releases/download/v${version}/BambuStudio_ubuntu-24.04-v${version}-20260601192128.AppImage";
    hash = "sha256-hbBThT8aI4d1zXri1NGVRONSYFkkKNInbKJ9y9X461M=";
  };

  appimageContents = pkgs.appimageTools.extract { inherit pname version src; };

  base = pkgs.appimageTools.wrapType2 {
    inherit pname version src;
    extraPkgs = pkgs: with pkgs; [ webkitgtk_4_1 glib-networking ];
  };

  bambu-studio = pkgs.symlinkJoin {
    name = "${pname}-${version}";
    paths = [ base ];
    nativeBuildInputs = [ pkgs.makeWrapper ];
    postBuild = ''
      install -Dm444 ${appimageContents}/BambuStudio.desktop \
        $out/share/applications/${pname}.desktop
      install -Dm444 ${appimageContents}/BambuStudio.png \
        $out/share/icons/hicolor/192x192/apps/${pname}.png
      substituteInPlace $out/share/applications/${pname}.desktop \
        --replace-fail 'Exec=AppRun' 'Exec=${pname}' \
        --replace-fail 'Icon=BambuStudio' 'Icon=${pname}'

      rm $out/bin/${pname}
      # BambuStudio resolves English via wxWidgets' language table, which asks
      # for the bare locale "en_US"/"en" (not "en_US.UTF-8"). NixOS only ships
      # the codeset-qualified locale, so the availability check fails and the
      # app falls back to a hardcoded "en_GB" locale that also doesn't exist,
      # then refuses to start ("Switching language to en_GB failed").
      # Advertising en_US.UTF-8 through the gettext LANGUAGE variable makes
      # wxWidgets pick en_US, which setlocale() accepts here.
      makeWrapper ${base}/bin/${pname} $out/bin/${pname} \
        --set GIO_EXTRA_MODULES ${pkgs.glib-networking}/lib/gio/modules \
        --set LANGUAGE en_US.UTF-8
    '';
  };
in
{
  home.packages = [ bambu-studio ];

  # A previous BambuStudio run may have persisted the bogus "en_GB" language
  # (see the wrapper comment above). The app trusts that value over LANGUAGE,
  # so rewrite it to en_US; the wrapper then keeps it on en_US.
  home.activation.bambuStudioLanguageFix =
    lib.hm.dag.entryAfter [ "writeBoundary" ] ''
      conf="${config.xdg.configHome}/BambuStudio/BambuStudio.conf"
      if [ -f "$conf" ]; then
        run ${pkgs.gnused}/bin/sed -i \
          's/"language": "en_GB"/"language": "en_US"/' "$conf"
      fi
    '';
}
