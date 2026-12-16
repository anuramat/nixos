# `decide QUESTION... < STATE`: the decision model's probability that the
# answer to the yes/no question about stdin is yes
{ pkgs, inputs, ... }:
let
  inherit (inputs.self.consts.llama) host decisionPort;
  decisionUrl = "http://${host}:${toString decisionPort}";
  decide = pkgs.writeShellApplication {
    name = "decide";
    runtimeInputs = with pkgs; [
      curl
      jq
    ];
    text = ''
      jq -Rs --arg q "$*" '{state: ., questions: {q: {type: "noul", instructions: $q}}}' |
        curl -sSf --json @- ${decisionUrl}/v1/systemone |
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
  agents.skills.decision-model = {
    description = "the user's decision model: yes/no, multiple-choice and scale questions about text and images, answered with probabilities; much cheaper than reading the text or image yourself, but much dumber, so use it for simple judgments made many times or unattended, e.g. watching a GUI app, screening commands or triaging logs; read before using it";
    commands = [ decide ];
    text = ''
      The decision model doesn't generate text: given a state (text, JSON
      and images) and questions about it, it returns the probability of
      each answer. It's one of Base Labs' decision models, served by qev at
      `${decisionUrl}/v1/systemone`, reachable from the sandbox and from
      every host; `GET ${decisionUrl}/v1/models` names the one that is
      served (`decision` in `nixos-configurations/anuramat-bgm5/llama.nix`).

      For a single yes/no question about text, `decide QUESTION... < STATE`
      prints the probability of yes.

      ## requests

      `POST /v1/systemone` with a JSON body:

      ```json
      {
        "state": "text, or any JSON value, which the model sees as indented JSON",
        "images": ["data:image/jpeg;base64,...", "https://..."],
        "questions": {
          "retry": {"type": "noul", "instructions": "Should the job be retried unchanged?"},
          "cause": {
            "type": "choice",
            "instructions": "What is the most likely cause?",
            "criteria": {"memory": "not enough RAM", "bug": "a bug in the code", "hardware": "a hardware fault"}
          },
          "severity": {"type": "score", "instructions": "How severe is this?", "criteria": ["harmless", "minor", "major", "critical"]}
        }
      }
      ```

      Each question's answer is in `.answers.NAME`:

      - `noul` (yes/no): `{"noul": P(yes)}`; an optional
        `"criteria": {"true": ..., "false": ...}` describes what each answer
        means.
      - `choice` (one of up to 255 options): `{"choice": BEST,
        "probabilities": {OPTION: P, ...}, "confidence": C}`, where C is the
        top probability rescaled from uniform (0) to certain (1).
      - `score` (a scale of up to 10 levels): `{"score": S, "probabilities":
        {"0": P, ...}, "legend": {"0": LEVEL, ...}, "confidence": C}`, where
        S is the expected level index, from 0.

      ## images

      Top-level `images` (data URLs or URLs) go before the state. To place
      images inside the state, pass `"media": [{"type": "image", "data":
      DATA_URL}, ...]` (or `"url"` instead of `"data"`), and write
      `<image:N>` where each belongs, numbered from 1 in order of appearance
      (see `nixos-configurations/anuramat-bgm5/decision-bot.py`).

      Images over 4096 tokens of 32x32 px (about 4.2 MP) are refused, and a
      whole request must fit in 16384 tokens: shrink images first, e.g.
      `magick IN -resize '4000000@>' OUT.jpg`. A base64 image is too long
      for a command-line argument, so pipe it:

      ```sh
      base64 -w0 shot.jpg |
        jq -Rs '{state: "a screenshot of the screen", images: ["data:image/jpeg;base64," + .],
          questions: {q: {type: "noul", instructions: "Is the game ready to run?"}}}' |
        curl -sSf --json @- ${decisionUrl}/v1/systemone | jq .answers.q.noul
      ```

      ## usage

      - Requests are served one at a time, and the model is shared with
        hostrun's reviews, the agents' Stop hooks and the user's bots: a
        text request takes about a second, one with a 2-4 MP image about
        8 s. You SHOULD ask all the questions about a state in one request,
        since the state is only processed once, and you MUST NOT flood it
        with parallel requests.
      - The questions and criteria are all the model knows about the task:
        make the instructions self-contained, say what counts as each answer,
        keep the options mutually exclusive, and add an `unknown` option when
        the state may not be enough to decide (see
        `home-modules/heavy-linux/agents/hostrun/questions.json`).
      - Before relying on a threshold, check it against labeled cases; e.g.
        `home-modules/heavy-linux/agents/hostrun/eval/eval.py` evaluates
        hostrun's questions.

      ## watching a GUI app

      To wait for something that only shows in a GUI, e.g. a download
      finishing or a game becoming ready to run, poll screenshots of it and
      notify the user once the model says yes. The screenshots need the
      user's niri session (`NIRI_SOCKET` for `niri msg`, `WAYLAND_DISPLAY`
      for `grim`), so write the script and ask the user to start it from a
      terminal there. For example, for a game in the Windows VM, shown by
      looking glass:

      ```sh
      #!/usr/bin/env bash
      # every 15 s, asks the decision model whether the game in the looking
      # glass window is ready to run; once it says yes, sends the screenshot
      # over tgfy and exits
      q='Is the game ready to run?'
      id=$(niri msg -j windows | jq '.[] | select(.app_id == "looking-glass-client") | .id')
      d=$(mktemp -d)
      trap 'rm -r "$d"' EXIT
      while :; do
      	rm -f "$d/shot.png"
      	niri msg action screenshot-window --id "$id" --path "$d/shot.png"
      	# niri writes the file after the command returns
      	until [ -s "$d/shot.png" ]; do sleep 0.2; done
      	magick "$d/shot.png" -resize '4000000@>' "$d/shot.jpg"
      	p=$(base64 -w0 "$d/shot.jpg" |
      		jq -Rs --arg q "$q" '{state: "a screenshot of a window", images: ["data:image/jpeg;base64," + .],
      			questions: {q: {type: "noul", instructions: $q}}}' |
      		curl -sSf --json @- ${decisionUrl}/v1/systemone | jq .answers.q.noul)
      	echo "$(date +%T) P(yes) = $p"
      	jq -en "$p > 0.5" >/dev/null && break
      	sleep 15
      done
      echo "$q yes, P = $p" | tgfy "$d/shot.jpg"
      ```

      - `niri msg windows` lists the windows' app IDs and titles; the ID
        changes when the app restarts.
      - `screenshot-window` works while the session is locked
        (`overlays/niri/niri-screenshot-window-when-locked.patch`), and a
        hidden window, e.g. on another workspace or behind the lock screen,
        still gets a frame callback every second, so it keeps redrawing.
      - For the whole screen, use `grim - | magick - -resize '4000000@>'
        "$d/shot.jpg"` instead; while the session is locked, grim captures
        the lock screen, so the model never says yes.
      - Each check takes about 8 s on top of the sleep. Before leaving it
        running, check the question on screenshots of both states, e.g.
        downloading and ready.
    '';
  };
}
