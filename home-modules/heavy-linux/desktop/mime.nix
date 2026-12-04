{
  lib,
  pkgs,
  ...
}:
let
  assign = app: types: lib.genAttrs types (_: app);
in
{
  xdg.mimeApps = {
    enable = true;
    # never fall back to darktable; image/fits is its one type that isn't under image/*: an
    # alias of application/fits
    associations.removed = assign "org.darktable.darktable.desktop" [
      "image/*"
      "image/fits"
    ];
    # the types that their desktop files list; an earlier package wins a shared type
    defaultApplicationPackages = with pkgs; [
      zathura
      firefox
      mpv
      swayimg
      neovim
    ];
    defaultApplications =
      assign "nvim.desktop" (
        map (v: "text/${v}") [
          "css"
          "csv"
          "javascript"
          "markdown"
          "tab-separated-values"
          "vnd.graphviz"
          "vtt"
          "troff"
        ]
      )
      // assign "swayimg.desktop" [
        "image/apng"
        "image/x-nikon-nef"
      ]
      // {
        "x-scheme-handler/magnet" = "transmission-gtk.desktop";
        "inode/directory" = "yazi.desktop";
      };
  };
}
