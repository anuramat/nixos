## stack

- pages are rendered on the server, one page per URL: you SHOULD NOT
  build an SPA, or use a client-side framework or client-side routing
- the default stack is Rust (see the `rust` skill): `axum` + `tokio`,
  `tower-http`, and `maud` for HTML, instead of template files
- there is no frontend build step: no npm, bundler, TypeScript or CSS
  preprocessor; CSS and JS are written by hand and served as they are
- third-party assets are pinned with Nix, e.g. npm tarballs as flake
  inputs, and served from the site's own origin; pages MUST NOT load
  anything from a third party: no CDNs, web fonts or analytics
- you SHOULD use a library only for what is genuinely hard, e.g. a
  lightbox; anything smaller is a few lines of vanilla code

## urls and navigation

- URLs are lowercase, with no extensions and no trailing slash: a path
  with one redirects (308) to the path without it
- status codes say what happened: an error page is never a 200, and
  every 404 gets the same page, added by one middleware
- the path mirrors the breadcrumbs, which are the navigation: a link
  to every ancestor of the page, then the page itself
- titles are the site's name, the first crumb and the last one

## html, css and js

- native elements and behaviour come first: real links (so that "save
  link as" and middle click work), real forms, and attributes such as
  `loading="lazy"`, `autofocus`, `required` and `download`, instead of
  scripted equivalents
- you SHOULD prefer CSS over JS
- JS is vanilla ES modules on native APIs (`fetch`, dynamic `import()`
  for heavy code), with no helper libraries
- for the look of the pages, see the `ui-design` skill

## docs and tests

- the site's behaviour (routes, auth, caching, redirects) is listed in
  the agent-oriented documentation checked into the repo, e.g. a
  "Behaviour" section of `AGENTS.md`: every item has a test, and you
  MUST update the list together with the code
- the Nix build runs the tests, so a failing test blocks the deploy

## demos

After implementing something with a web interface, you SHOULD
start a demo for the user to try, unless that takes a lot of
extra work. A demo MUST listen on port @demoPort@: the firewall
opens it for this purpose, and only to the tailnet, so the demo
has to be reachable on the host's Tailscale address, not just on
localhost. If a demo needs a password, it MUST be `password`.
