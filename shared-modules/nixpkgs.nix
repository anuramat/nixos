{ inputs, ... }:
{
  nixpkgs = {
    config = {
      allowUnfree = true;
      # zotero 10 only runs on Firefox ESR 140, which is EOL; drop once zotero 11 lands
      allowInsecurePredicate = pkg: inputs.nixpkgs.lib.getName pkg == "firefox-esr-140-bin-unwrapped";
    };
    overlays = [ inputs.self.overlays.default ];
  };
}
