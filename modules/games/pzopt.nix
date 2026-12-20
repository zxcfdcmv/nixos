{ config, pkgs, lib, userSettings, ... }:

let
  gameDir = ".local/share/Steam/steamapps/common/ProjectZomboid/projectzomboid";

  # 覆盖类按游戏 revision 编译；升级游戏后改 revision 并更新 hash。
  revision = "bda9fe80f6";
  hash = "sha256-8EF0qcBPrapEWvQVpa6mLLwwfm3dxn4Ro5DHm/pEDCo=";

  pzopt =
    let
      src = pkgs.fetchurl {
        url = "${userSettings.githubProxy}/https://github.com/xD3I/PZ_Optimization/releases/latest/download/pzopt-${revision}-classes.zip";
        inherit hash;
      };
    in
    pkgs.runCommand "pzopt-${revision}" {
      nativeBuildInputs = [ pkgs.unzip ];
    } ''
      mkdir -p $out
      unzip -q ${src} -d $out
    '';
in
{
  home.activation.pzopt = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    PZOPT_SRC="${pzopt}"
    PZOPT_DST="${config.home.homeDirectory}/${gameDir}"
    if [ -d "$PZOPT_DST" ] && [ "$(cat "$PZOPT_DST/pzopt/.nix-store-path" 2>/dev/null)" != "$PZOPT_SRC" ]; then
      chmod -R u+w "$PZOPT_DST/pzopt" "$PZOPT_DST/media/lua/client/pzopt" "$PZOPT_DST/media/lua/shared/pzopt" 2>/dev/null || true
      chmod u+w "$PZOPT_DST"/media/shaders/pzopt_* 2>/dev/null || true
      rm -rf "$PZOPT_DST/pzopt" "$PZOPT_DST/media/lua/client/pzopt" "$PZOPT_DST/media/lua/shared/pzopt"
      rm -f "$PZOPT_DST"/media/shaders/pzopt_*
      cp -r "$PZOPT_SRC/." "$PZOPT_DST/"
      find "$PZOPT_DST/pzopt" "$PZOPT_DST/media/lua/client/pzopt" "$PZOPT_DST/media/lua/shared/pzopt" -type d -exec chmod u+w {} +
      chmod u+w "$PZOPT_DST/media/shaders"/pzopt_*
      printf '%s' "$PZOPT_SRC" > "$PZOPT_DST/pzopt/.nix-store-path"
    fi
  '';
}
