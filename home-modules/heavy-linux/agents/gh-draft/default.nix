# GitHub issues and PRs that agents draft, and the user reviews, edits and
# files with `gh draft` (gh-draft.sh): a draft is an untracked directory in the
# one that the agent was started in
{
  config,
  pkgs,
  ...
}:
let
  ghDraft = pkgs.writeShellApplication {
    name = "gh-draft";
    # gh's extensions are named after pname
    derivationArgs.pname = "gh-draft";
    runtimeInputs = with pkgs; [
      config.programs.gh.package
      git
      gnused
    ];
    runtimeEnv = { inherit (config.home.sessionVariables) GHQ_ROOT; };
    text = builtins.readFile ./gh-draft.sh;
  };
in
{
  programs.gh.extensions = [ ghDraft ];

  navi.cheats.agents = ''
    # review a PR that an agent drafted: its diff, in the repo's clone in ghq
    gh draft review <draft>

    # check out the commit that a drafted PR's patches apply to
    gh draft base <draft>

    # check out a drafted PR's branch, rebuilt from its patches
    gh draft checkout <draft>

    # file an issue or PR that an agent drafted
    gh draft send <draft>

    $ draft: dirname */title
  '';

  agents.skills.gh-draft = {
    description = "drafting GitHub issues and PRs, e.g. reporting a bug upstream or upstreaming a patch, for the user to review and file; read before writing one";
    text = ''
      You can't file anything on GitHub: you write a draft, which the user
      reviews, edits and files with `gh draft`. A draft is a new directory
      NAME in the one that you were started in, not in a worktree of yours,
      which is gone once you land it; you leave it untracked, so you don't
      need the lock to write it. NAME is a short kebab-case name of the
      issue or the PR, which also names the PR's branch. The draft holds:

      - `repo` -- `OWNER/REPO`, the upstream repository;
      - `title` -- a single line;
      - `body.md` -- the description, following the repository's
        issue or PR template (under `.github/`), if it has one;
      - for a PR, its commits, exported with `git format-patch --base=BASE
        -o DRAFT BASE..HEAD`, BASE being the upstream commit that they
        apply to, and DRAFT the draft's absolute path; the user applies
        them with `git am`, so their commit messages are what upstream
        sees.

      To prepare a PR:

      1. BASE is the tip of the default branch (`git ls-remote
         https://github.com/OWNER/REPO HEAD`), unless the user says
         otherwise.
      2. Work in a clone of your own, also if you were started in a clone
         of the repository: `git clone --depth=1 --revision=BASE
         https://github.com/OWNER/REPO /tmp/NAME`, which fetches just
         BASE. To revise an existing draft, apply its patches to their
         BASE (`git am`) first: the user may have edited them.
      3. Make the change, e.g. port a patch of ours onto BASE; build and
         test it, and commit it, following the repository's contributing
         guidelines.
      4. Export the commits into the draft, removing the draft's old
         patches first.

      Then tell the user the draft's absolute path, and the commands: `gh
      draft review PATH` (a PR's diff), `gh draft send PATH` (files it).
    '';
  };
}
