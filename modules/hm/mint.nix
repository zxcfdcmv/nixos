{ pkgs, config, userSettings, ... }:

let
  mintfixed-version = "3.0-beta.1";
  cjk-python = pkgs.python3.withPackages (ps: [ ps.fonttools ]);

  mintfixed = pkgs.stdenv.mkDerivation {
    pname = "mint";
    version = mintfixed-version;

    src = pkgs.fetchurl {
      url = "${userSettings.githubProxy}/https://github.com/Wasserkleber/mintfixed/releases/download/mintfixed_${mintfixed-version}/mintfixed_${mintfixed-version}-linux-x86_64.tar.gz";
      hash = "sha256-FyJLKJ/HrJav6oTn+CI0kksEO3BBH5kgkP8w2kqt2w8=";
    };

    nativeBuildInputs = [ pkgs.autoPatchelfHook pkgs.makeWrapper cjk-python ];
    buildInputs = [ pkgs.stdenv.cc.cc.lib pkgs.glibc ];

    dontUnpack = true;

    installPhase = ''
      mkdir -p $out/bin
      tar -xzf $src
      ${cjk-python}/bin/python -m fontTools.subset \
        ${pkgs.wqy_microhei}/share/fonts/truetype/wqy-microhei.ttc \
        --font-number=0 \
        --text-file=${../../assets/games/drg/mint-cjk-chars.txt} \
        --output-file=cjk.ttf \
        --layout-features= --no-hinting --drop-tables+=GSUB,GPOS,GDEF,DISIG
      python3 ${../../assets/games/drg/mint-cjk-patch.py} \
        mintfixed_${mintfixed-version}-linux-x86_64 cjk.ttf mintfixed-patched
      install -m755 mintfixed-patched $out/bin/mint-real
      cat > $out/bin/mint <<'WRAPPER'
#!/bin/sh
here="$(dirname "$0")"
if [ "$1" = "mod" ]; then
  shift
  exec ${cjk-python}/bin/python3 ${../../assets/games/drg/mint-mod.py} "$@"
fi
exec "$here/mint-real" "$@"
WRAPPER
      chmod 755 $out/bin/mint
    '';

    postFixup = ''
      wrapProgram $out/bin/mint \
        --prefix LD_LIBRARY_PATH : ${pkgs.lib.makeLibraryPath (with pkgs; [
          wayland libxkbcommon libX11 libxcb libXcursor libXi libXrandr libXext libglvnd
        ])} \
        --prefix __EGL_VENDOR_LIBRARY_FILENAMES : "/run/opengl-driver/share/glvnd/egl_vendor.d/50_mesa.json" \
        --set LIBGL_DRIVERS_PATH /run/opengl-driver/lib/dri \
        --set MESA_LOADER_DRIVER_OVERRIDE iris
    '';
  };

  mint-loader-src = ../../assets/games/drg/mint-loader;

  # 通用 UE4SS.Lite 模组加载器：作为 Mintfixed native mod 加载，扫描
  # .../native_mods/data/mint_loader/mods/*/dll/main.dll 并调用 ue4ssl_mod_start_v1 等导出。
  mint-loader = pkgs.stdenv.mkDerivation {
    pname = "mint-loader-dll";
    version = "1.0.0";

    nativeBuildInputs = [ pkgs.pkgsCross.mingwW64.stdenv.cc ];
    dontUnpack = true;

    buildPhase = ''
      runHook preBuild
      cp ${mint-loader-src}/mint-loader.c ${mint-loader-src}/mint_native_mod.h .
      chmod u+w mint-loader.c mint_native_mod.h
      x86_64-w64-mingw32-gcc -shared -O2 -s -static -Wall -Wextra -Werror \
        -o mint_loader.dll mint-loader.c
      runHook postBuild
    '';

    installPhase = ''
      install -Dm644 mint_loader.dll $out/mint_loader.dll
    '';
  };

in {
  home = {
    packages = [ mintfixed ];

    file = {
      # 链整个目录而不是单个文件：MINT/Mintfixed 保存时用「临时文件 + rename」，
      # 单文件软链会被覆盖成普通文件，之后仓库就收不到更新了。
      # config 里有 mod.io OAuth token，已在 .gitignore 中排除。
      ".config/mint".source =
        config.lib.file.mkOutOfStoreSymlink "/home/${userSettings.username}/nixos/assets/games/drg/mint";

      # Mintfixed Native Mods 标签页里添加这个 DLL。
      ".local/share/mint/loader/mint_loader.dll".source =
        "${mint-loader}/mint_loader.dll";

      # Combined Presets 装备预设。链整个目录：mod 存档会先写临时文件再改名，
      # 单文件软链会被覆盖成普通文件。
      ".local/share/Steam/steamapps/common/Deep Rock Galactic/FSD/Saved/SaveGames/Mods/EquipmentPresets".source =
        config.lib.file.mkOutOfStoreSymlink "/home/${userSettings.username}/nixos/assets/games/drg/presets/EquipmentPresets";

      ".local/share/Steam/steamapps/common/Deep Rock Galactic/FSD/Saved/SaveGames/Mods/CustomizeWeaponFOV".source =
        config.lib.file.mkOutOfStoreSymlink "/home/${userSettings.username}/nixos/assets/games/drg/presets/CustomizeWeaponFOV";

      # Engine.ini 是渲染 cvar（Bloom/AO/SSR/体积雾等），游戏运行时不会改写，可只读托管。
      # GameUserSettings.ini 会随设置/按键改写，不能这样托管（会写不进去）。
      ".local/share/Steam/steamapps/common/Deep Rock Galactic/FSD/Saved/Config/WindowsNoEditor/Engine.ini".source =
        ../../assets/games/drg/Engine.ini;
    };
  };
}
