# `agent-haiku SYSTEM TYPE`: haiku's answer to the message on stdin, as JSON, of
# the JSON schema TYPE; fails without one
{ lib, pkgs, ... }:
{
  lib.agents.haiku = pkgs.writeShellApplication {
    name = "agent-haiku";
    runtimeInputs = [ pkgs.jq ];
    text = ''
      # claude adds what it finds in its directory, like the state of a git
      # repo, to the request, which makes for worse answers; without
      # settings, so without hooks, and without tools, which take up most of
      # a request; a schema, as haiku otherwise thinks out loud at times;
      # --verbose, as the output is an array of all the messages with it, and
      # without it that or just the last one, depending on the version
      cd /
      ${lib.getExe pkgs.claude-code} -p --model haiku --no-session-persistence --setting-sources "" --tools "" \
        --system-prompt "$1" --output-format json --verbose \
        --json-schema "{\"type\": \"object\", \"properties\": {\"answer\": $2}, \"required\": [\"answer\"], \"additionalProperties\": false}" |
        jq 'last.structured_output | if . then .answer else error("no answer") end'
    '';
  };
}
