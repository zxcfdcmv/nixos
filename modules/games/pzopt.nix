{ config, pkgs, lib, userSettings, ... }:

let
  gameDir = ".local/share/Steam/steamapps/common/ProjectZomboid/projectzomboid";

  # 覆盖类按游戏 revision 编译；升级游戏后改 revision 并更新 hash。
  revision = "bda9fe80f6";
  hash = "sha256-QT9i1i7e0LPRcYa0lWEksdMrZPUtlVlhECRj+aq+PFc=";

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
      find "$PZOPT_DST" -maxdepth 4 \( -name pzopt -o -name 'pzopt_*' \) -type d -exec chmod -R u+w {} + 2>/dev/null || true
      find "$PZOPT_DST/media/shaders" -maxdepth 1 -name 'pzopt_*' -exec chmod u+w {} + 2>/dev/null || true
      find "$PZOPT_DST" -maxdepth 4 \( -name pzopt -o -name 'pzopt_*' \) -type d -exec rm -rf {} + 2>/dev/null || true
      rm -f "$PZOPT_DST"/media/shaders/pzopt_*
      cp -r "$PZOPT_SRC/." "$PZOPT_DST/"
      find "$PZOPT_DST" -maxdepth 4 \( -name pzopt -o -name 'pzopt_*' \) -type d -exec chmod -R u+w {} + 2>/dev/null || true
      find "$PZOPT_DST/media/shaders" -maxdepth 1 -name 'pzopt_*' -exec chmod u+w {} + 2>/dev/null || true
      printf '%s' "$PZOPT_SRC" > "$PZOPT_DST/pzopt/.nix-store-path"
    fi
  '';
}
