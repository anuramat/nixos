# `decide QUESTION... < STATE`: the decision model's probability that the
# answer to the yes/no question about stdin is yes
{ pkgs, inputs, ... }:
let
  inherit (inputs.self.consts.llama) host decisionPort;
  decide = pkgs.writeShellApplication {
    name = "decide";
    runtimeInputs = with pkgs; [
      curl
      jq
    ];
    text = ''
      jq -Rs --arg q "$*" '{state: ., questions: {q: {type: "noul", instructions: $q}}}' |
        curl -sSf --json @- http://${host}:${toString decisionPort}/v1/systemone |
        jq .answers.q.noul
    '';
  };
  # `rank [-fp] QUESTION... < ITEMS`: the lines of stdin, sorted by the decision model's
  # probability that the answer to the yes/no question about each is yes, highest first; -f:
  # the lines are paths, and the question is about the file at each; -p: print the probability
  # before each line
  rank = pkgs.writeShellApplication {
    name = "rank";
    runtimeInputs = [ decide ];
    text = ''
      files="" from=2
      while getopts fp opt; do
        case $opt in
          f) files=1 ;;
          p) from=1 ;;
          *) exit 2 ;;
        esac
      done
      shift $((OPTIND - 1))
      while IFS= read -r item; do
        # the model refuses a request over 16384 tokens, which 16 kB fit in, whatever the text;
        # dense text of that size takes about 10 s
        if [ "$files" ]; then head -c 16000 "$item"; else printf '%s\n' "$item"; fi |
          decide "$@" | tr '\n' '\t'
        printf '%s\n' "$item"
      done | sort -srg | cut -f "$from-"
    '';
  };
in
{
  home.packages = [
    decide
    rank
  ];
  navi.cheats.tools = ''
    # sort the lines of a file by how likely the decision model's answer to a yes/no question about each is yes, with the probabilities
    rank -p <question> < <file>

    # sort files by how likely the decision model's answer to a yes/no question about each is yes, with the probabilities
    fd -t f | rank -fp <question>
  '';
  lib.agents.decide = decide;
}
