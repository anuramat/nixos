{ inputs, ... }:
{
  networking.openconnect.interfaces.uhd.autoStart = true;
  home-manager.users.${inputs.self.consts.user.username} = {
    programs.niri.settings.input.touchpad.tap = true;
  };
}
