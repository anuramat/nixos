{ config, lib, ... }:
{
  plugins = {
    gitlinker.enable = true;
    neogit.enable = true;

    gitsigns = {
      enable = true;
      settings = {
        sign_priority = 1000;
        signs_staged =
          lib.genAttrs
            [
              "add"
              "change"
              "delete"
              "topdelete"
              "changedelete"
              "untracked"
            ]
            (_: {
              text = "▎";
            });
      };
    };
  };

  keymaps =
    let
      inherit (config.lib) keymap cmd;
      setAction = key: action: cmd "n" key "Gitsigns ${action}" "gitsigns: ${action}";
    in
    [
      # stage
      (keymap "v" "<leader>gs" {
        __raw = ''function() require("gitsigns").stage_hunk({ vim.fn.line("."), vim.fn.line("v") }) end'';
      } "gitsigns: stage selection")
      (setAction "<leader>gs" "stage_hunk")
      (setAction "<leader>gS" "stage_buffer")

      # reset
      (keymap "v" "<leader>gr" {
        __raw = ''function() require("gitsigns").reset_hunk({ vim.fn.line("."), vim.fn.line("v") }) end'';
      } "gitsigns: reset selection")
      (setAction "<leader>gr" "reset_hunk")
      (setAction "<leader>gR" "reset_buffer")

      # navigation
      (setAction "]h" "nav_hunk next")
      (setAction "[h" "nav_hunk prev")

      # text objects
      (keymap
        [
          "o"
          "x"
        ]
        "ih"
        { __raw = ''function() require("gitsigns").select_hunk({ greedy = false }) end''; }
        "gitsigns: inside hunk"
      )
      (keymap [
        "o"
        "x"
      ] "ah" { __raw = ''function() require("gitsigns").select_hunk() end''; } "gitsigns: around hunk")

      # misc
      (setAction "<leader>gb" "blame_line")
      (setAction "<leader>gp" "preview_hunk")
      (setAction "<leader>gd" "diffthis")
    ];
  nonfiles = [
    "NeogitStatus"
    "NeogitPopup"
  ];
}
