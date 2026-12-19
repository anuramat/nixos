# the sessions' titles, for the hooks of ./claude.nix and ./codex.nix, which
# have a session titled again whenever it gets new requests: the user's
# prompts and answers, and the messages from other sessions (../sessions),
# which steer a session as much; the other notifications (background tasks,
# jobs) don't change what it's about
{
  lib,
  pkgs,
  ...
}:
{
  lib.agents.title = {
    # jq: `prompt` takes a prompt to the requests in it: the messages from
    # other sessions in one that a notification or a message makes, else all
    # of it; `delivered` takes what a hook added to the context to the
    # messages from other sessions in it
    jq = ''
      def notice: test("^<(agent-message|job-finished|task-notification)[ >]");
      def messages: scan("<agent-message[^>]*>[\\s\\S]*?</agent-message>");
      def prompt: if notice then messages else . end;
      def delivered: select(notice) | messages;
    '';

    # `agent-title DIR`, with the requests that the session got on stdin, a
    # JSON array of strings, oldest first: unless their last ones are the
    # ones it was last titled from (DIR/prompts), has haiku title it from
    # them, appends the title to DIR/titles, and prints it
    script = pkgs.writeShellApplication {
      name = "agent-title";
      runtimeInputs = with pkgs; [
        coreutils
        jq
      ];
      text = ''
        # the last of each, the last 10
        prompts=$(jq -c 'reduce .[] as $p ([]; . - [$p] + [$p]) | .[-10:] | map(.[:1000])')
        [ "''${prompts:-[]}" != '[]' ] && [ "$prompts" != "$(cat "$1/prompts" 2>/dev/null)" ] || exit 0
        # before the title, which takes seconds: a hook that runs in the
        # meantime, e.g. at the end of a short turn, has nothing to title
        printf '%s\n' "$prompts" >"$1/prompts"
        system='You name the sessions of a coding agent. The user message holds the requests that the agent got in one session, oldest first, each in <prompt> tags: the prompts of its user, the answers of its user to its questions, and the messages of other sessions, in <agent-message> tags, which give it work of its own too. Give the session a title that says what it is about now, not who asked, in 2 to 6 words, like "Fix flaky darktable benchmark": if the subject has changed, name only the latest one; a short reply, a side question, a quick command or a request to wait does not change it, and is no subject. No quotes, colon or period.'
        # claude adds what it finds in its directory, like the state of a git
        # repo, to the request, which makes for worse titles; without
        # settings, so without hooks, and without tools, which take up most of
        # a request; a schema, as haiku otherwise thinks out loud at times
        title=$(cd / && jq -r '.[] | "<prompt>\(.)</prompt>"' <<<"$prompts" |
          ${lib.getExe pkgs.claude-code} -p --model haiku --no-session-persistence --setting-sources "" --tools "" \
            --system-prompt "$system" --output-format json \
            --json-schema '{"type": "object", "properties": {"title": {"type": "string"}}, "required": ["title"], "additionalProperties": false}' |
          jq -r 'last | .structured_output.title // empty')
        [ -n "$title" ]
        printf '%s\n' "$title" >>"$1/titles"
        printf '%s\n' "$title"
      '';
    };
  };
}
