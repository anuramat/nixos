# flashback (the overlay of its flake), for the hosts with a GPU it can use
{ inputs, ... }:
{
  home-manager.users.${inputs.self.consts.user.username}.darktable.flashback = true;
}
