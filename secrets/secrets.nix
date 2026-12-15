let
  flake = builtins.getFlake (toString ../.);
  recipients =
    flake.outputs.keys
    |> builtins.attrValues
    |> builtins.concatMap (h: h.clientKeys ++ h.knownHostsKeys)
    # the only ssh key types age supports
    |> builtins.filter (k: builtins.match "ssh-(ed25519|rsa) .*" k != null);
in
[
  "anthropic.age"
  "cachix.age"
  "cerebras.age"
  "claudecode.age"
  "gemini.age"
  "groq.age"
  "minimax.age"
  "ollama.age"
  "openai.age"
  "openrouter.age"
  "perplexity.age"
  "zai.age"
  "hdotp.age"
  "hdpw.age"
  "uc3-pw.age"
  "uc3-totp.age"
  "uc3-key.age" # private ssh key, registered with the cluster
  "tgfy-token.age"
  "tgfy-id.age"
  "agent.age" # private ssh key for agents
  "nikon.age" # PTP/IP UUID for Z5II
  "baseten.age"
  "decision-bot-token.age" # Telegram bot of bgm5's decision-bot
  "decision-bot-config.age" # its chat and categories
  "ctrlsn.age"
  "syncthing-gui.age" # GUI password, plaintext or bcrypt hash
  "github-token.age" # `access-tokens = github.com=...` line for nix.conf
  "kagimail.age" # Kagi Mail app-specific password
]
|> map (x: {
  name = x;
  value = {
    publicKeys = recipients;
  };
})
|> builtins.listToAttrs
