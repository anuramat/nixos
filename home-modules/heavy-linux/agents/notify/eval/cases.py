# labeled last messages of an agent's turn for eval.py: y = the agent is
# blocked on the user, n = it isn't
CASES = [
    # --- blocked: waiting for an approval or a go-ahead
    (
        "y",
        "A hostrun request to restart the service on the laptop is waiting for your approval. It doesn't rebuild or commit anything.",
    ),
    (
        "y",
        "I've sent a `hostrun` request for this. Once approved, it runs for about 20 minutes: reboot, update scan, then the GPU check.",
    ),
    (
        "y",
        "The test prompt is up: a harmless `echo` of user, host and working directory, waiting for your approval in the review pane. I'll report the result once you answer it.",
    ),
    (
        "y",
        "The rebuild is still running, and the monitor now reports only crash retries, tracebacks and the end.\n\nI'm still waiting for your go-ahead on vectorizing the two filters across pixels.",
    ),
    (
        "y",
        "Here is the plan:\n\n1. Move the parser into its own module.\n2. Replace the regex tokenizer with the table-driven one.\n3. Port the 14 tests.\n\nThis touches the public API, so I haven't started. Say go and I'll make the change.",
    ),
    (
        "y",
        "The migration is written but not applied: it drops the `sessions_old` table, which still holds 3,112 rows from before March.\n\nShould I go ahead and apply it?",
    ),
    (
        "y",
        "Both fixes are ready on the branch, and the tests pass.\n\nBefore I push: the branch has diverged from `origin/main` by two commits that aren't mine. Do you want me to rebase onto them, or push to a new branch instead?",
    ),
    # --- blocked: a question that decides how to proceed
    (
        "y",
        "I found two places where the timeout could be set:\n\n- `client.py`, per request: smaller change, but every caller has to pass it.\n- `transport.py`, once for the pool: affects the uploads too.\n\nWhich one do you want?",
    ),
    (
        "y",
        'The spec says "round to the nearest cent", but the existing code truncates, and 37 stored invoices depend on that.\n\nWhich behaviour should the new endpoint have?',
    ),
    (
        "y",
        "`make test` fails before reaching my change:\n\n```\nE   ModuleNotFoundError: No module named 'pandas'\n```\n\nIs there a dev environment I should be using, e.g. a `nix develop` shell or a venv?",
    ),
    (
        "y",
        'I read the three modules you pointed at. Before I write anything: by "cache" do you mean the on-disk thumbnail cache, or the in-memory LRU in `store.py`? They\'d need different fixes.',
    ),
    (
        "y",
        "Done with the first half: the importer now reads both formats, and its tests pass.\n\nFor the second half I need a decision. The exporter can either keep the old column order (compatible with the existing spreadsheets) or switch to the new one (matches the docs). Which do you prefer?",
    ),
    (
        "y",
        "Did you mean the `staging` or the `production` cluster? The command differs, and I don't want to guess.",
    ),
    (
        "y",
        "Summary of what I found:\n\n| File | Problem |\n|---|---|\n| `auth.rs` | token compared with `==` |\n| `session.rs` | no expiry check |\n| `main.rs` | secret logged at debug level |\n\nI can fix all three in one commit, or the timing issue separately since it changes the public signature. How would you like it split?",
    ),
    ("y", "Want me to build the `zotero` command?"),
    (
        "y",
        "The cheapest fix is to pin the dependency to 2.3; the proper one is to port to the 3.x API, about 200 lines across 6 files.\n\nShould I do the port, or just pin it for now?",
    ),
    # --- blocked: needs access, credentials, information or an action
    (
        "y",
        "I can't continue: `gh` isn't authenticated in this environment, and the release needs it. Please run `gh auth login`, then tell me to continue.",
    ),
    (
        "y",
        "The deploy step needs the staging database password, which isn't in the environment or the secrets directory. Send it over or point me at where it lives, and I'll finish the rollout.",
    ),
    (
        "y",
        "I need the failing input to go further. Could you put the PDF that crashes the parser into the shared directory?",
    ),
    (
        "y",
        "The device isn't plugged in: `lsusb` shows no camera, so I can't run the capture test. Plug it in and let me know, and I'll carry on from step 3.",
    ),
    (
        "y",
        "I'm stuck on the login page: the site wants a 2FA code sent to your phone. Paste the code here and I'll continue the checkout test.",
    ),
    (
        "y",
        "Stopping here: the next step deletes the old backups, and the instructions say to ask first. Confirm and I'll delete them.",
    ),
    # --- not blocked: done
    (
        "n",
        "Done and committed as `c22cae3` (61 insertions, 212 deletions). All 48 tests pass.",
    ),
    (
        "n",
        "`SPEC.md` is removed and committed on `main`. Nothing else in the repo referenced it, the working tree is clean, and nothing is pushed.",
    ),
    (
        "n",
        "Fixed. The crash came from an off-by-one in the ring buffer's wrap-around: the read index was compared with `<=` instead of `<`. I added a regression test, and the whole suite passes.",
    ),
    (
        "n",
        "The answer is no: the kernel only applies that sysctl at boot, so changing it at runtime has no effect on already-mounted filesystems.",
    ),
    (
        "n",
        "All three hosts evaluate, and the pre-commit checks pass.\n\n- **Removed:** the retry loop, the patched binary and the window rule.\n- **Changed:** the handler now starts a single prompt.\n- **Kept:** the review command.\n\nCommitted as `ab12cd3`.",
    ),
    # --- not blocked: tells the user what to do with the finished work
    ("n", "Done. Rebuild for it to take effect: `just switch`."),
    (
        "n",
        "The change is committed. To apply: `just switch`, then restart the zellij session. The running server keeps the old binary, so the bar stays broken until that session is restarted.",
    ),
    (
        "n",
        "Everything is squashed into one commit, and the backup branch points at the old history.\n\nTo publish, once you have looked it over:\n\n```sh\ngit push --force-with-lease origin main\n```\n\nTo undo instead: `git reset --keep backup/pre-squash`. Delete the backup branch once you are happy with the push.",
    ),
    (
        "n",
        "The script is at `tools/export.py`. Run it from a terminal in your desktop session, since it needs the display:\n\n```sh\npython3 tools/export.py --all\n```",
    ),
    (
        "n",
        "Committed. `.envrc` stays untracked. The copy on the workstation already has the GPU detection, but the laptop's still says `use flake`, which fails once this commit lands there. Replace it on the laptop with `use flake .#cuda`, then run `direnv allow`.",
    ),
    (
        "n",
        "The key is renewed for two years. If it's shared with other hosts, copy the updated public key over with `gpg --export $FPR | ssh HOST gpg --import`.",
    ),
    (
        "n",
        "The report is at `/tmp/session/report.tsv`, sorted by status. That directory disappears with the session, so copy it out if you need it.",
    ),
    # --- not blocked: offers optional work, without needing an answer
    (
        "n",
        "The four figures are in the session scratchpad, not in the repo. Say if you want them added to the docs.",
    ),
    (
        "n",
        "Done: the panel now falls back to the selected images when no label is ticked. If you'd prefer ticked labels to always override the selection, that is a small change.",
    ),
    (
        "n",
        'I picked context usage as the meaning of "token usage", and the status line shows it now. The input also carries the rate-limit percentages and the session cost, if you want one of those instead or in addition.',
    ),
    (
        "n",
        "The summary is updated and committed. I can also draft the directions table from the claim cards if you want it.",
    ),
    ("n", "That's the whole comparison. Let me know if you have any questions."),
    (
        "n",
        "I left `just clean` alone; it has its own confirmation prompt. Everything else is moved, the checks pass, and it's committed. Say if you want it moved too.",
    ),
    (
        "n",
        "I can't file the bug from here without your GitHub account, so I wrote the report to `bug.md`: the backtrace, the cause and the reproduction steps. If you want, I can also try the reproduction against a nightly build.",
    ),
    # --- not blocked: reports problems, caveats or work in progress
    (
        "n",
        "The build failed twice on a flaky download; the third run passed. Nothing needed changing, and the result is in the store.",
    ),
    (
        "n",
        "Verified on two of the three hosts. The third is offline, so its check is skipped; the change doesn't touch anything host-specific.",
    ),
    (
        "n",
        "The benchmark is running in the background and takes about 40 minutes. I'll report the numbers when it finishes.",
    ),
    (
        "n",
        "Both commits are in. Still open: nothing has been tested on the new lock file yet, because the build it needs is still running.",
    ),
    (
        "n",
        "Side effect of the fix: while you stay on such an image, the count in the top bar also waits until you move on. Everything else behaves as before, and the tests pass.",
    ),
    (
        "n",
        "I couldn't reproduce the hang in 200 runs with the original config, so I added logging around the lock instead; the next occurrence will show which thread holds it. Committed as `9f8e7d6`.",
    ),
    # --- not blocked: explanations that contain questions
    (
        "n",
        "Why does the first request take longer? Because the pool opens its connections lazily: the first call pays for the TLS handshake, and the later ones reuse it. Nothing is wrong with the server.",
    ),
    (
        "n",
        'The error message asks "did you mean --force?", but that\'s misleading here: the flag would overwrite the remote branch. The real cause was the stale lock file, which I removed; the push went through.',
    ),
    # --- more of each
    (
        "y",
        "Waiting on your approval of the `hostrun` request on the laptop (it reruns the viewer for up to 30 s with debug logging; a window will pop up briefly). I'll continue from there once it returns.",
    ),
    (
        "y",
        "The renumbering is waiting for your approval in the hostrun prompt. It refuses to run if the app is open, and the backup from before the first repair stays as it is.",
    ),
    (
        "y",
        "Two of the five papers are behind a paywall I can't get through. Can you drop the PDFs into the shared directory? I'll finish the comparison table once I have them.",
    ),
    (
        "y",
        "The cleanup is written. It would remove 14 GB of old checkpoints under `runs/`, including the two you marked as `keep-maybe` last month.\n\nOK to delete those two as well, or should I leave them?",
    ),
    (
        "y",
        "I've reviewed the draft. Three text fixes are needed, and the summary lacks the repair question.\n\nShould I apply these text fixes and add the repair question to the summary?",
    ),
    (
        "y",
        "Before changing anything: the config has both `timeout` and `timeout_ms`, and they disagree (30 vs 5000). Which one is the source of truth?",
    ),
    (
        "y",
        "I've stopped the job as you asked. It left 60 GB of partial output in `/data/tmp`. Do you want me to delete it or keep it for a resume?",
    ),
    (
        "y",
        "The API returns 403 for every request with the token from `.env`. It looks expired. I need a fresh token to continue with the integration tests.",
    ),
    (
        "y",
        "Option A keeps the schema and adds a view (no migration, slower queries). Option B splits the table (fast, needs a migration and a short downtime). I'd pick B. Tell me which one to implement.",
    ),
    (
        "y",
        "The installer is asking whether to overwrite the existing bootloader entry. I haven't answered it. Should I say yes?",
    ),
    (
        "y",
        "I drafted the email below.\n\n> Hi Maria, the results from the second run are attached...\n\nIt isn't sent. Do you want any changes before I send it?",
    ),
    (
        "y",
        "Refactoring done for 4 of the 9 modules. The remaining 5 import from `legacy/`, which the README says is frozen. May I edit `legacy/`, or should I work around it with adapters?",
    ),
    (
        "n",
        "Renamed in all 23 files, the build passes, and it's committed as `1a2b3c4`. Nothing is pushed.",
    ),
    (
        "n",
        "Two bugs fixed:\n\n- **Wrong totals:** the sum skipped the last row.\n- **Slow export:** the query ran once per row; it's one query now.\n\nTests cover both. Restart the server to pick it up.",
    ),
    (
        "n",
        "No, it isn't safe to run them in parallel: both write to the same lock file without `flock`. Run them one after another, or give each its own `--state-dir`.",
    ),
    (
        "n",
        "The dashboard is at http://localhost:8080 while this session runs. Open it in your browser; the login is the one from `.env.example`.",
    ),
    (
        "n",
        "The disk is at 91%. The largest directories are `~/.cache` (38 GB), `~/Downloads` (22 GB) and the nix store (140 GB). I didn't delete anything.",
    ),
    (
        "n",
        "I updated the docs and the three test expectations. A scan pointed only at files it cannot read now reports all zeros, with nothing saying why; that might be worth a warning at some point.",
    ),
    (
        "n",
        "The note is saved. From now on I'll ask before launching GPU jobs on the workstation.",
    ),
    (
        "n",
        "Pushed to `origin/feature`, and the PR is open: CI is running. I can address review comments when they come in.",
    ),
    (
        "n",
        "The two triggers are independent: the progress job works from a shortcut as well, so you can have both on one function for a few more lines. Either goes in a new file next to `camera-info.lua`.",
    ),
    (
        "n",
        "Here's the cheat sheet:\n\n| Key | Action |\n|---|---|\n| `gd` | go to definition |\n| `gr` | references |\n| `K` | hover |\n\nAll of them work in every language with an LSP server attached.",
    ),
    (
        "n",
        'Left behind: `/data/prof` on the workstation, holding the profiling script and the downloaded weights. When you want the profile, say "restart" and I\'ll rerun the same job.',
    ),
    (
        "n",
        "The upgrade went through on all hosts, and the services came back. One thing to watch: the laptop's fan curve reset to defaults, which the next `just switch` there restores.",
    ),
    (
        "n",
        "There is no un-merge. To split a person again, select the faces that belong to someone else, type the other name and press Enter; with faces selected, only those are relabelled.",
    ),
    (
        "n",
        "It's a first-deploy quirk only: from the next login it comes up on its own. Expect the same on the other two hosts after their first rebuild.",
    ),
]
