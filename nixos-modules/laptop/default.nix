{
  imports = [
    ./ancs4linux.nix
    ./battery-graph.nix
    ./eduroam.nix
    ./power.nix
    ./keyboard.nix
  ];
  networking.openconnect.interfaces.uhd.autoStart = true;
}
