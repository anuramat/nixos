{
  pkgs,
  lib,
  config,
  ...
}:
let
  exiftool = lib.getExe pkgs.exiftool;
  home = config.home.homeDirectory;
  inherit (config.darktable) edid flashback;
  displayProfile = "darktable/color/out/display.icc";
  # darktable rewrites darktablerc on exit, so these are pinned on
  # activation instead, leaving the rest of the file to darktable
  settings = pkgs.writeText "darktablerc" (
    lib.generators.toKeyValue { } (
      {
        compress_xmp_tags = "never";
        "darkroom/ui/sidebar_scroll_default" = "TRUE";
        "plugins/ai/enabled" = "TRUE";
        "plugins/collect/filmroll_sort" = "folder name";
        "plugins/imageio/storage/disk/file_directory" =
          "${home}/darktable_export_$(YEAR)-$(MONTH)-$(DAY)_$(HOUR)-$(MINUTE)-$(SECOND)/$(ROLL.NAME[1])/$(FILE.NAME)";
        "plugins/lighttable/act_on" = "FALSE";
        "plugins/lighttable/extended_pattern" =
          "$(FILE_NAME).$(FILE_EXTENSION) $(SIDECAR_TXT) $(NL) $(EXIF.DATE.REGIONAL) $(EXIF.TIME.REGIONAL)";
        "plugins/lighttable/thumbnail_raw_min_level" = "720p";
        preview_downsampling = "original";
        run_crawler_on_start = "TRUE";
        thumbtable_fractional_scrolling = "TRUE";
        "session/base_directory_pattern" = "${home}/img/darktable";
      }
      // lib.optionalAttrs (edid != null) {
        "ui_last/color/display_type" = 0; # DT_COLORSPACE_FILE
        "ui_last/color/display_filename" = "${config.xdg.configHome}/${displayProfile}";
      }
      // config.darktable.settings
    )
  );
in
{
  options.darktable = {
    # more darktablerc keys to pin
    settings = lib.mkOption {
      type = with lib.types; attrsOf str;
      default = { };
    };
    # EDID of the display, from /sys/class/drm/*/edid, to build its profile from
    edid = lib.mkOption {
      type = with lib.types; nullOr path;
      default = null;
    };
    flashback = lib.mkEnableOption "flashback, and its panel in the lighttable";
  };

  config = {
    home.packages = [ pkgs.darktable ] ++ lib.optional flashback pkgs.flashback;
    xdg.configFile."darktable/luarc".source = pkgs.concatText "luarc" (
      [
        (pkgs.replaceVars ./camera-info.lua {
          inherit exiftool;
          # interpolated to copy it alone: a bare path would become a dangling
          # reference into the flake's source
          exiftoolConfig = "${./exiftool.config}";
        })
        (pkgs.replaceVars ./strip-metadata.lua { inherit exiftool; })
        ./generate-cache.lua
      ]
      ++ lib.optional flashback pkgs.flashback.panel
    );
    home.activation.darktablerc = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
      target=${lib.escapeShellArg "${config.xdg.configHome}/darktable/darktablerc"}
      merged=$(mktemp)
      mkdir -p "$(dirname "$target")"
      touch "$target"
      ${lib.getExe pkgs.gawk} -F= '
        NR == FNR { set[$1] = $0; next }
        $1 in set { print set[$1]; delete set[$1]; next }
        1
        END { for (k in set) print set[k] }
      ' ${settings} "$target" >"$merged"
      run mv "$merged" "$target"
    '';
    xdg.configFile.${displayProfile} = lib.mkIf (edid != null) {
      source =
        pkgs.runCommand "display.icc"
          {
            nativeBuildInputs = [ (pkgs.python3.withPackages (p: [ p.pygobject3 ])) ];
            GI_TYPELIB_PATH = lib.makeSearchPath "lib/girepository-1.0" [
              pkgs.colord
              pkgs.glib.out
            ];
          }
          ''
            python3 ${./display-icc.py} ${edid} $out
          '';
    };
  };
}
