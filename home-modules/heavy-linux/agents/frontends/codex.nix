{
  pkgs,
  config,
  lib,
  ...
}:
let
  inherit (config.lib) agents;

  codexHome = config.xdg.configHome + "/codex";
  codexCfgPath = codexHome + "/config.toml";

  dir = ''"$(printf '%s' "$hook" | jq -r .cwd)"'';
  notify = agents.notifyHooks "codex" { inherit dir; };

  # Codex sends the animated title to the pane (OSC 0) and its state via
  # OSC 7501. Use the saved thread name, token count and activity (the header
  # of the latest reasoning summary in the current turn, which codex's status
  # line shows while it works, and claude reports as its message) for the
  # picker and fleet monitor. The session hook supplies the thread id.
  sessionMetadata = pkgs.writeShellScript "codex-session-metadata" ''
    id=$(cat "$1/session" 2>/dev/null)
    [[ $id =~ ^[0-9a-f-]{36}$ ]] || exit 0
    codex_home=${lib.escapeShellArg codexHome}
    title=$(tac "$codex_home/session_index.jsonl" 2>/dev/null | jq -cnR --arg id "$id" '
      first(inputs | fromjson? | select(.id == $id) | .thread_name) | select(length > 0)')

    context=null activity=null
    if [ -r "$codex_home/state_5.sqlite" ]; then
      rollout=$(${lib.getExe pkgs.sqlite} -readonly "$codex_home/state_5.sqlite" \
        "SELECT rollout_path FROM threads WHERE id = '$id';")
      if [ -f "$rollout" ]; then
        context=$(tac "$rollout" | jq -cnR '
          first(inputs | select(contains("\"type\":\"token_count\"")) | fromjson?
            | select(.type == "event_msg" and .payload.type == "token_count")
            | .payload.info | select(.model_context_window)
            | {total_input_tokens: .last_token_usage.input_tokens, context_window_size: .model_context_window})')
        # none once the turn has ended, or before its first summary
        activity=$(tac "$rollout" | jq -cnR '
          first(inputs | select(test("\"type\":\"(reasoning|task_started|task_complete|turn_aborted)\"")) | fromjson? | .payload
            | select(.type == "reasoning" and (.summary | length > 0) or (.type | IN("task_started", "task_complete", "turn_aborted"))))
          | select(.type == "reasoning") | .summary[-1].text | split("\n")[0] | ltrimstr("**") | rtrimstr("**")')
      fi
    fi
    jq -cn --argjson title "''${title:-null}" --argjson context "''${context:-null}" --argjson activity "''${activity:-null}" \
      '{title: $title, context_window: $context, activity: $activity}'
  '';

  # merged into config.toml, which keeps what codex writes there, e.g. the
  # notices it has shown
  codexCfg = {
    hooks = agents.sessions.withHooks {
      # also runs before the plan mode prompt
      Stop = [ notify.stop ];
      PreToolUse = [
        (notify.ask ".tool_input.questions[0].question" // { matcher = "^request_user_input"; })
      ];
    };
    notice = {
      hide_full_access_warning = true;
    };
    tui = {
      terminal_title = [
        "activity"
        "thread-name"
      ];
      status_line = [
        "model-with-reasoning"
        "current-dir"
        "branch-changes"
        "run-state"
        "context-remaining"
        "five-hour-limit"
        "weekly-limit"
        "total-input-tokens"
        "total-output-tokens"
      ];
      status_line_use_colors = true;
      # replaced by the notify hooks, which say it's codex
      notifications = false;
      keymap.composer = {
        queue = "alt-enter";
      };
    };
    model_reasoning_effort = "xhigh";
    plan_mode_reasoning_effort = "xhigh";
    model_reasoning_summary = "detailed";
    personality = "pragmatic";

    # meh
    projects."/etc/nixos".trust_level = "trusted";
    projects."${config.home.sessionVariables.GHQ_ROOT}/github.com/anuramat/vicode".trust_level =
      "trusted";

    model_verbosity = "low";

    web_search = "live"; # "disabled" | "cached" | "live"
    service_tier = "default"; # "fast" | "default"

    sandbox_mode = "workspace-write";
    sandbox_workspace_write.network_access = true;

    features = {
      terminal_resize_reflow = true;
      prevent_idle_sleep = false;
      personality = true;
      apps = false; # chatgpt apps
      steer = true; # interrupt by sending a message
      unified_exec = false; # background bash
      shell_snapshot = true; # persist shell
      memories = true;
      daemon_auto_start = false; # multiple instances share a single backend; NOTE causes problems because the sandbox wrapper is configured for a specific project
      # messaging between sessions, and a view of them (/agents) like claude's
      # agent view, which ../sessions does instead; subagents stay
      agent_message_board = false;
      agent_message_board_mcp = false;
      wake_on_agent_messages = false;
      tui_multi_backend = false;
    };

    desktop = {
      conversationDetailMode = "STEPS_PROSE";
      sansFontSize = 14;
      codeFontSize = 13;
      ambient-suggestions-enabled = false;
      localeOverride = "en-US";
      show-context-window-usage = true;
      composerEnterBehavior = "enter";
      followUpQueueMode = "steer";
      git-pull-request-merge-method = "merge";
      reviewDelivery = "detached";
      enabled-reasoning-efforts = [
        "low"
        "medium"
        "high"
        "xhigh"
        "ultra"
        "max"
      ];
      usePointerCursors = false;
      composerPlainTextMode = true;
    };
  };
  env = {
    CODEX_HOME = codexHome;
  };
  codex = config.lib.agents.mkPackage {
    package = pkgs.codex;
    # hook trust is a hash of the hook, store paths included, so every
    # rebuild would ask to trust them again; bwrap is the boundary anyway
    args = [
      "--dangerously-bypass-approvals-and-sandbox"
      "--dangerously-bypass-hook-trust"
    ];
    inherit env;
    extraRwDirs = [
      codexHome
    ];
  };
in
{
  config = {
    lib.agents.codexSessionMetadata = sessionMetadata;
    drift.scripts.codex = config.lib.home.toml.drift codexCfg codexCfgPath;
    home.sessionVariables = env;
    home = {
      packages = [
        codex
        pkgs.chatgpt
      ];
      activation = {
        codexConfig = config.lib.home.toml.set codexCfg codexCfgPath;
      };
    };
    xdg.configFile = {
      "codex/AGENTS.md" = {
        text = config.lib.agents.instructions.codex;
      };
    }
    // agents.mkSkillLinks "codex";
    # spawn_agent's description forbids subagents unless AGENTS.md asks for
    # them; this leaves them to codex's judgment, as claude's are to claude's
    agents.instructions.Environment.codex = ''
      - You MAY spawn subagents whenever you judge that delegation or parallel work helps, without being asked to, and set their `model` to what the subtask needs.
    '';
  };
}
