# the git remote of ~/notes on every host: `anuramat-root:notes.git`
{
  config,
  inputs,
  pkgs,
  ...
}:
let
  user = config.users.users.${inputs.self.consts.user.username};
in
{
  systemd.services.notes-repo = {
    wantedBy = [ "multi-user.target" ];
    unitConfig.ConditionPathExists = "!${user.home}/notes.git";
    serviceConfig = {
      Type = "oneshot";
      User = user.name;
    };
    script = "${pkgs.git}/bin/git init -q --bare ${user.home}/notes.git";
  };
}
