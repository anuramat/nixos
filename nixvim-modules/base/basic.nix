{ config, lib, ... }:
{
  # filetypes of buffers that aren't files, left out of the status line; each
  # plugin's module adds its own
  options.nonfiles = lib.mkOption { type = with lib.types; listOf str; };
  config = {
    nonfiles = [ "help" ];
    diagnostic.settings = {
      severity_sort = true;
      update_in_insert = true;
      signs = false;
    };
    extraConfigVim = lib.mkBefore (builtins.readFile ./base.vim); # sets mapleader, must run first

    opts = {
      # q -- adds comment leader on format
      # r -- adds comment leader on newline
      # j -- removes leader on line join
      formatoptions = "qj";
    };
    globals = {
      matchparen_timeout = 50;
      matchparen_insert_timeout = 50;

      inherit (config) nonfiles;
    };
    autoCmd = lib.mkBefore [
      {
        # $VIMRUNTIME ftplugins clobber the global value with their own
        # buffer-local one (e.g. sh.vim does `setlocal fo+=croql`); this fires
        # after them, since ftplugins are enabled before init is sourced, and
        # before per-filetype FileType autocmds so they can add to it
        # see :h ftplugin-overrule
        event = "FileType";
        command = "setlocal formatoptions=${config.opts.formatoptions}";
      }
    ];
    userCommands = {
      Trim = {
        command = "%s/ \\+$//g";
      };
    };
    keymaps =
      let
        inherit (config.lib) cmd;
      in
      [
        (cmd "n" "<c-j>" "cnext" "next qf item")
        (cmd "n" "<c-k>" "cprev" "prev qf item")
      ];
  };
}
