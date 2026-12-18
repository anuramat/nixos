# the fleet core (SLOP, see README.md): one binary, `fleet`, with the hub, the
# daemon and the CLI
{ lib, ... }:
final: _prev: {
  fleet = final.rustPlatform.buildRustPackage {
    pname = "fleet";
    inherit ((lib.importTOML ./Cargo.toml).package) version;
    src = lib.fileset.toSource {
      root = ./.;
      fileset = lib.fileset.unions [
        ./Cargo.toml
        ./Cargo.lock
        ./clippy.toml
        ./src
        ./tests
      ];
    };
    cargoLock.lockFile = ./Cargo.lock;
    # the tests' mock logind is on a bus of its own
    nativeCheckInputs = [ final.dbus ];
    meta.mainProgram = "fleet";
  };
}
