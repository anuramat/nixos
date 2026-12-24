# the agents' memories: files in each repo, instead of the agents' own stores,
# which are off (`autoMemoryEnabled`, `features.memories`), so that claude and
# codex share them, and git keeps their history and syncs them; frontends/ add
# the index, memory/MEMORY.md, to the context of every session
{
  # sessions append lines to the index in parallel, in worktrees of their own
  programs.git.attributes = [ "/memory/MEMORY.md merge=union" ];

  agents.instructions.Memory = {
    order = 25;
    text = ''
      What you learn in one session reaches the later ones, of any agent,
      as memories: files in `memory/` in the root of the repo, one fact per
      file. `memory/MEMORY.md` is their index, a line per memory: `-
      [Title](NAME.md) -- hook`. If the repo has one, it's already in your
      context, as it was when the session started; you read a memory itself
      once its line looks relevant. It was true when it was written: before
      you rely on a file, function or flag that it names, check that it
      still exists. A memory, `memory/NAME.md`:

      ```markdown
      ---
      name: NAME, a short kebab-case slug
      description: a one-line summary, to judge its relevance by
      metadata:
        type: user | feedback | project | reference
      ---

      The fact. Link related memories with [[their-name]].
      ```

      - `user`: who the user is, e.g. their expertise and preferences.
      - `feedback`: how the user wants you to work, corrections as well as
        confirmed approaches; add a `**Why:**` and a `**How to apply:**`
        line.
      - `project`: ongoing work, goals, decisions and constraints, with
        absolute dates; add the same two lines.
      - `reference`: where to find something outside the repo.

      You SHOULD save such facts without being asked, once you're
      reasonably sure of them:

      - You MUST NOT save what the repo already records (code, docs, git
        history), or what matters only to the current conversation.
      - Before you add a memory, look for one that covers the fact, and
        update it instead; delete the ones that turn out to be wrong.
      - Keep the index in step: it's all that later sessions see at first.
      - Memories are committed and landed like any other change, in commits
        of their own, with the scope `memory`.
      - In a public repo, anyone can read them: you MUST leave out quotes
        of the user, personal details, and anything about access (accounts,
        logins, addresses), and ask the user if a fact is useless without
        them. A repo is public if `git ls-remote
        https://github.com/OWNER/REPO` works, as you have no credentials.
      - A fact that isn't about the repo, e.g. one about a host, or how the
        user wants agents to work anywhere, belongs in these instructions
        or in a skill: suggest that to the user instead.
      - You MUST NOT keep memories anywhere else, e.g. in a store of your
        own.
    '';
  };
}
