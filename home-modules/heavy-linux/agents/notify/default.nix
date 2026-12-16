# notifies the user wherever they are: shown on this host, then routed by
# notify-forward to an unlocked peer or the phone
{
  config,
  inputs,
  lib,
  osConfig ? null,
  ...
}:
let
  inherit (inputs.self.consts.llama) host decisionPort;
in
{
  config = {
    lib.agents.notify = config.lib.ntfy.send "notify" "desktop-${osConfig.networking.hostName}";
    home.packages = lib.mkIf (osConfig != null) [ config.lib.agents.notify ];
    agents.instructions.Environment.text = ''
      - If user asks you to "notify" them about something, `notify` command is implied. It is for alerts that need the user's attention now: it sends a notification to whichever machine the user is at, or to their phone. Usage: `echo 'text message' | notify`; the message must be under ${toString inputs.self.consts.ntfy.messageSizeLimit} bytes, with no attachments -- use `tgfy` for files.
    '';
    # `notifyHooks AGENT { dir, name }`: hook matcher groups, shared by claude
    # and codex, that notify with the title "AGENT(HOST:DIR:ID): NAME"; DIR is a
    # shell word and NAME an optional shell command, both with the hook's
    # input in $hook, and ID the session's, see ../sessions, left out without
    # one; unlike the agents' built-in notifications, they don't
    # depend on terminal focus:
    # - `ask JQ`: the body is JQ applied to the hook's input, cut to 500
    #   characters
    # - `stop`: for the Stop hook; the body is the turn's last message, and
    #   it only notifies if that message leaves the agent blocked on the user,
    #   as the decision model sees it (blocked.json, evaluated by
    #   eval/eval.py); a decision model that doesn't answer counts as blocked
    lib.agents.notifyHooks =
      agent:
      {
        dir,
        name ? "",
      }:
      let
        hook = guard: jqMessage: {
          hooks = [
            {
              command = # bash
                ''
                  hook=$(cat)
                  ${guard}
                  dir=${dir}
                  id=$(${config.lib.agents.sessions.id})
                  name=$(${name})
                  printf '%s' "$hook" | jq -r '(${jqMessage})[:500]' |
                    notify -t "${agent}($(uname -n):''${dir##*/}''${id:+:$id})''${name:+: $name}"
                '';
              type = "command";
            }
          ];
        };
      in
      {
        ask = hook "";
        stop = hook ''
          calm=$(printf '%s' "$hook" |
            jq --slurpfile q ${./blocked.json} '{state: .last_assistant_message, questions: {q: $q[0]}}' |
            curl -sSf --max-time 5 --json @- http://${host}:${toString decisionPort}/v1/systemone |
            jq '.answers.q.noul <= 0.5')
          [ "$calm" != true ] || exit 0
        '' ''.last_assistant_message // "turn complete"'';
      };
  };
}
