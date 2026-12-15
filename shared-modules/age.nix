{
  lib,
  inputs,
  config,
  pkgs,
  ...
}:
let
  isNixOS = config ? system;
  secretsRoot = ../secrets;
  # age warns on every decrypt that the recipients, ssh keys, aren't post-quantum
  quietAge = pkgs.writeShellScriptBin "age" ''
    AGE_PQC_WARNINGS=SILENCE_I_KNOW_ITS_NOT_SAFE exec ${lib.getExe pkgs.age} "$@"
  '';
in
{
  age = {
    secrets =
      with builtins;
      readDir secretsRoot
      |> attrNames
      |> filter (lib.hasSuffix ".age")
      |> map (x: {
        name = lib.removeSuffix ".age" x;
        value = {
          file = /${secretsRoot}/${x};
        }
        // lib.optionalAttrs isNixOS { owner = inputs.self.consts.user.username; };
      })
      |> builtins.listToAttrs;
  }
  // (if isNixOS then { ageBin = lib.getExe quietAge; } else { package = quietAge; });
}
