A patch to third-party code is either:

- a fix: a bug by upstream's own standards, e.g. a crash, or behaviour
  that contradicts its documentation; fixes are meant to go upstream;
- a feature: anything else, e.g. new behaviour, a local preference, or
  a workaround for a local setup; features stay local.

A patch holds one fix or one feature: a change that does several things
is split into patches of their own, unless its parts only make sense
together. Fixes come before features in the list that applies them, and
a patch that needs another one says so in its message.

Any change but packaging goes in a patch file. Inline edits, e.g.
`substituteInPlace` in a Nix `postPatch`, are only for packaging:
rewriting paths, or substituting values from the build, e.g. store
paths.

A patch file starts with a commit message, above the first diff: a
subject line, a blank line, the body, and a `Patch-Type: fix` or
`Patch-Type: feature` trailer. The message describes behaviour, not
code: the diff shows the code. No line of it may start like a diff
(`diff `, `--- `, `+++ `, `*** `, `Index: `), or `patch` takes it for
one.

A fix's message holds everything upstream needs to accept it, written
for its maintainers, not for the project that applies it: a subject in
upstream's commit convention, the bug, how to reproduce it, what
defines the expected behaviour (docs, a man page, an RFC), and the fix
in a few sentences. It names the upstream issue or PR, if there is one.

A feature's message describes its behaviour, and its use case if the
user gave one.

Whenever a patch changes, its message is updated to match.
