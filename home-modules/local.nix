# physical machines
{
  config,
  inputs,
  pkgs,
  ...
}:
{
  imports = [ inputs.self.homeModules.todo ];

  home.packages = with pkgs; [
    smartmontools # storage
  ];

  programs = {
    todo = {
      enable = true;
      file = "${config.home.homeDirectory}/notes/todo.txt";
    };
    # vaultwarden cli
    rbw = {
      enable = true;
      settings = {
        inherit (inputs.self.consts.user) email;
        base_url = "https://vault.ctrl.sn";
        pinentry = config.services.gpg-agent.pinentry.package;
      };
    };
  };
}
