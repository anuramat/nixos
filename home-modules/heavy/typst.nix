# TODO try removing tmpdir
{ pkgs, ... }:
let
  # minimal valid pdf file
  pdfPlaceholder = pkgs.writeText "placeholder.pdf" ''
    %PDF-1.
    1 0 obj<</Pages 2 0 R>>endobj
    2 0 obj<</Kids[3 0 R]/Count 1>>endobj
    3 0 obj<</Parent 2 0 R>>endobj
    trailer <</Root 1 0 R>>
  '';
  hotdoc = pkgs.writeShellApplication {
    name = "hotdoc";
    runtimeInputs = with pkgs; [
      typst
      zathura
      coreutils # mktemp --tmpdir is GNU-only; BSD mktemp would otherwise win on darwin
    ];
    text =
      # bash
      ''
        typ=$(realpath "$1")
        shift
        pdf="$(mktemp --tmpdir "$(basename -s .typ "$typ")-XXXXXXXX.pdf")"
        cat ${pdfPlaceholder} >"$pdf"
        zathura "$pdf" &>/dev/null &
        trap 'kill $!' EXIT
        typst watch "$@" "$typ" "$pdf"
      '';
  };
in
{
  home.packages = [
    pkgs.typst
    hotdoc
  ];
  navi.cheats.tools = ''
    # preview a typst document, recompiling it on every change
    hotdoc <typ>

    $ typ: find . -maxdepth 3 -name '*.typ'
  '';
  xdg.dataFile =
    let
      packageName = "preamble";
      version = "1.0.0";
      rootDir = "typst/packages/local/${packageName}/${version}";
      entrypoint = "lib.typ";
    in
    {
      "${rootDir}/${entrypoint}".text = # typst
        ''
          #let conf(doc) = {
            set terms(separator: ":  ")
            doc
          }
        '';
      "${rootDir}/typst.toml".text = # toml
        ''
          [package]
          name = "${packageName}"
          version = "${version}"
          entrypoint = "${entrypoint}"
        '';
    };
}
