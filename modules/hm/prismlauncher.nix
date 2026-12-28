{
  config,
  pkgs,
  lib,
  userSettings,
  ...
}:
let
  repo = "${userSettings.dotfilesDir}/assets/games/prismlauncher";
  instanceDir = "26.4.1 Fabric(1)";
  prismData = ".local/share/PrismLauncher";

  fileLinks = [
    {
      target = "${prismData}/prismlauncher.cfg";
      source = "prismlauncher.cfg";
    }
    {
      target = "${prismData}/instances/${instanceDir}/instance.cfg";
      source = "MC/instance.cfg";
    }
    {
      target = "${prismData}/instances/${instanceDir}/mmc-pack.json";
      source = "MC/mmc-pack.json";
    }
    {
      target = "${prismData}/instances/${instanceDir}/minecraft/options.txt";
      source = "MC/options.txt";
    }
    {
      target = "${prismData}/instances/${instanceDir}/minecraft/options.nmuk.txt";
      source = "MC/options.nmuk.txt";
    }
  ];

  dirLinks = [
    {
      target = "${prismData}/instances/${instanceDir}/minecraft/config";
      source = "MC/config";
    }
  ];

  prismBase = pkgs.prismlauncher.override {
    jdks = [
      pkgs.zulu21
      pkgs.zulu25
    ];
  };

  resync = lib.concatMapStrings (l: ''
    __target=${lib.escapeShellArg "${config.home.homeDirectory}/${l.target}"}
    __repo=${lib.escapeShellArg "${repo}/${l.source}"}
    if [ -e "$__target" ] && [ ! -L "$__target" ]; then
      cp -f "$__target" "$__repo"
    fi
    ln -sfn "$__repo" "$__target"
  '') fileLinks;

  prism = pkgs.symlinkJoin {
    name = "prismlauncher-sync-${prismBase.version}";
    paths = [ prismBase ];
    postBuild = ''
      rm "$out/bin/prismlauncher"
      cat > "$out/bin/prismlauncher" <<'WRAPPER'
      #!${pkgs.bash}/bin/bash
      set -u
      resync() {
      ${resync}
      }
      resync
      ${prismBase}/bin/prismlauncher "$@"
      status=$?
      resync
      exit $status
      WRAPPER
      chmod +x "$out/bin/prismlauncher"
    '';
  };
in
{
  home.packages = [ prism ];

  home.file = lib.listToAttrs (
    map (l: {
      name = l.target;
      value = {
        source = config.lib.file.mkOutOfStoreSymlink "${repo}/${l.source}";
        force = true;
      };
    }) (fileLinks ++ dirLinks)
  );
}
