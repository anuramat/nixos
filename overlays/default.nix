{
  inputs,
  lib,
  ...
}:
let
  flakes =
    _: prev:
    (lib.mapAttrs (_: v: v.packages.${prev.stdenv.hostPlatform.system}.default) {
      inherit (inputs)
        vicode
        nix-auth
        claude-code
        codex
        chatgpt
        claude-desktop
        ghostty
        noctalia
        ;
    });

  overrides =
    final: prev:
    let
      unstable = import inputs.nixpkgs-unstable {
        inherit (prev) config;
        inherit (prev.stdenv.hostPlatform) system;
      };
      unstable-slow = import inputs.nixpkgs-unstable-slow {
        inherit (prev) config;
        inherit (prev.stdenv.hostPlatform) system;
      };
    in
    {
      inherit (unstable-slow)
        linux-firmware
        rocmPackages

        ollama
        ollama-rocm
        ollama-vulkan
        llama-cpp
        llama-cpp-rocm
        llama-cpp-vulkan
        ;

      # unstable-slow's kernel with nixpkgs' packaging of the modules built against it:
      # unstable-slow's come without the certificates that aggregateModules needs
      linuxPackages_latest = prev.linuxPackagesFor unstable-slow.linux_latest;

      inherit (unstable)
        rnote
        typst
        ;

      # firefox links onnxruntime, which config.rocmSupport (bgm5) builds from source, and
      # firefox with it
      firefox-unwrapped = prev.firefox-unwrapped.override {
        onnxruntime = prev.onnxruntime.override { rocmSupport = false; };
      };

      # over plain ssh images are too slow, so they're drawn as text blocks;
      # previewers also run when the preview pane is hidden, drawing to an empty area;
      # plugins can't sort files, so the `sort exif-*` modes order them by whatever the exif
      # plugin puts in the directory size map, the only per-file data plugins can hand to the sorter
      yazi-unwrapped = prev.yazi-unwrapped.overrideAttrs {
        postPatch = ''
          substituteInPlace yazi-adapter/src/drivers/drivers.rs --replace-fail \
            'let mut drivers: Self = emu.into();' \
            'if yazi_shared::in_ssh_connection() && !env_exists("ZELLIJ_SESSION_NAME") { return D::Chafa; }
            let mut drivers: Self = emu.into();'
          substituteInPlace yazi-core/src/tab/preview.rs --replace-fail \
            'YAZI.plugin.previewers.matches(&file, &mime) else {' \
            'YAZI.plugin.previewers.matches(&file, &mime).filter(|_| !yazi_config::LAYOUT.get().preview.is_empty()) else {'
          substituteInPlace yazi-fs/src/sorting.rs --replace-fail \
            'Random,' \
            'Random, ExifDate, ExifShutter,'
          substituteInPlace yazi-fs/src/entries.rs --replace-fail \
            'if changed && self.sorter.by == SortBy::Size {' \
            'if changed && matches!(self.sorter.by, SortBy::Size | SortBy::ExifDate | SortBy::ExifShutter) {'
          substituteInPlace yazi-fs/src/sorter.rs --replace-fail \
            'SortBy::Random => {' \
            'SortBy::ExifDate | SortBy::ExifShutter => items.sort_unstable_by(|a, b| {
              promote!(a, b);
              self.fallback(a, b, self.cmp(sizes.get(&a.key()), sizes.get(&b.key())))
            }),
            SortBy::Random => {'
        '';
      };

      # the compact bar, a role of the bars plugin, takes the "Zellij" text before the session
      # name from a `prefix` config key;
      # zellij embeds its default plugins prebuilt, and only trusts embedded ones;
      # images are too slow over ssh, so a client attached over ssh reports no image support:
      # zellij answers the image queries for the attached clients, and sends images only to
      # the ones that support them; panes made by a plain, floating or stacked NewPane aren't
      # told what the attached clients support, and answer as if they supported everything;
      # 0.46 has no unicode placeholders, which neovim places its images with: the patch is
      # https://github.com/zellij-org/zellij/pull/5878;
      # 0.46.0 leaks the client of every `zellij action` (the fleet's zellij publisher polls with them) into the
      # bars plugin, until it hits its memory limit and the bar turns into "ERROR IN PLUGIN":
      # https://github.com/zellij-org/zellij/issues/5953, fixed in 0.46.1
      # a pane without a name of its own shows the title of the program's report with the id
      # `title` (OSC 7501) over the one that the program sets (OSC 0/2), which claude redraws
      # with a spinner, and only from its own idea of the session's title;
      # `list-panes --json` has each report's `working_since_ms`, since when the program has been working or blocked,
      # which zellij tracks, but otherwise only shows once it's done, as how long it worked;
      zellij-unwrapped =
        let
          bars = prev.pkgsCross.wasi32.rustPlatform.buildRustPackage {
            pname = "zellij-bars";
            inherit (prev.zellij-unwrapped) version src cargoDeps;
            patches = [ ./zellij-compact-bar-prefix.patch ];
            cargoBuildFlags = [ "-p bars" ];
            # rustc passes wasm-ld flags, but nixpkgs makes the cc wrapper the linker
            env.RUSTFLAGS = "-Clinker=${lib.getExe' prev.lld "wasm-ld"}";
            doCheck = false;
            installPhase = "install -Dt $out target/*/release/bars.wasm";
          };
        in
        prev.zellij-unwrapped.overrideAttrs (old: {
          patches = old.patches or [ ] ++ [
            (final.fetchpatch {
              url = "https://github.com/zellij-org/zellij/compare/9e7be20f5c150a748a27e5ace89dbe505fa6c137...63cecdbc5c8105b50c6e2f1861892191770933e8.diff";
              # the changelog doesn't match 0.46.0's
              excludes = [ "CHANGELOG.md" ];
              hash = "sha256-ITbir+w8lWVXQ9MF24qaOQB+1teBM+95xjmDmSH133Q=";
            })
            (final.fetchpatch {
              url = "https://github.com/zellij-org/zellij/commit/ad3041d6dc1fcb223dd993e73e0a0c6041523470.diff";
              hash = "sha256-zfWLmRi62r++tOGYb2ROnB8KzdM10B8c3/IGP0Io4Gk=";
            })
            ./zellij-status-title.patch
            ./zellij-working-since.patch
          ];
          postPatch = old.postPatch + ''
            cp ${bars}/bars.wasm zellij-utils/assets/plugins/
            substituteInPlace zellij-client/src/lib.rs --replace-fail \
              'let support_kitty_graphics_protocol = config_options' \
              'let support_kitty_graphics_protocol = std::env::var_os("SSH_CONNECTION").is_none() && config_options'
            substituteInPlace zellij-client/src/stdin_ansi_parser.rs --replace-fail \
              '.any(|attribute| attribute == "4")' \
              '.any(|attribute| attribute == "4") && std::env::var_os("SSH_CONNECTION").is_none()'
            substituteInPlace zellij-server/src/tab/mod.rs --replace-fail \
              ')) as Box<dyn Pane>
                        },
                    };' \
              ')) as Box<dyn Pane>
                        },
                    };
                    if let Some(supported) = self.kitty_host_support {
                        new_pane.update_kitty_host_support(supported);
                    }
                    if let Some(supported) = self.sixel_host_support {
                        new_pane.update_sixel_host_support(supported);
                    }'
          '';
        });
      zellij = prev.zellij.override { inherit (final) zellij-unwrapped; };

      darktable =
        (unstable.darktable.override {
          withAi = true;
          gmic = unstable.gmic.overrideAttrs (old: {
            cmakeFlags = (old.cmakeFlags or [ ]) ++ [ (lib.cmakeBool "ENABLE_OPENCV" false) ];
          });
        }).overrideAttrs
          (old: {
            patches = (old.patches or [ ]) ++ [
              ./darktable-lua-info-rows.patch
              # lens correction from the metadata that Nikon Z bodies embed (verified on Z5II and
              # Z8 files)
              ./darktable-nikon-lens-correction.patch
              # resetting a module when editing a style deletes it from the style
              ./darktable-style-reset.patch
              # lens correction and denoise (profiled) enabled on every image
              ./darktable-auto-presets.patch
              # a "script" sort order: the order of the images that a Lua script passes to
              # darktable.gui.libs.filtering.script_order
              ./darktable-sort-by-script.patch
              # darktable.collection[i] in Lua ran the whole query of the collection for one image
              ./darktable-lua-collection-index.patch
              # a strip above the filmstrip with the group of the active image; clicking an image
              # there, or stepping to it with up/down, shows it, also one that the collapsed group
              # hides, while the filmstrip and the selection stay where they are; actions take an
              # image shown in the full preview, culling or the darkroom alone, also when its group
              # is collapsed, and when that makes a filter hide it, it stays where it is until
              # another image is shown, as long as its group has another image; shift+r rejects
              # the whole group
              ./darktable-group-strip.patch
              # showing an image in the full preview took 0.2 s on a 3200x2000 screen, most of it
              # in the filter that scales the thumbnail
              ./darktable-preview-scaling.patch
              # a yes/no dialog, like the one of "discard history", took a hidden window for its
              # parent, a closed context menu of the mask manager, and crashed in GDK
              ./darktable-dialog-parent.patch
              # dragging a timeline selection past the last image ended it at the last capture time
              # from when darktable started, before its start once newer images were imported
              ./darktable-timeline-bounds.patch
            ];
          });

      # `trash empty` asserts that every info file's payload exists, following symlinks, so it
      # panics on an orphaned info file or a trashed dangling symlink
      trashy = prev.trashy.overrideAttrs {
        postPatch = ''
          substituteInPlace $cargoDepsCopy/source-registry-0/trash-2.1.5/src/freedesktop.rs \
            --replace-fail 'assert!(file.exists());' \
            'if file.symlink_metadata().is_err() {
              std::fs::remove_file(info_file).map_err(|e| fsys_err_to_unknown(&info_file, e))?;
              continue;
            }'
        '';
      };

      # an implicit modifier leaves the layout of the buffer to the driver, and mesa 26.3 on
      # intel picks one that no modifier describes, so the compositor can't import the buffer
      # (and reports garbage as its modifier, until
      # https://gitlab.freedesktop.org/mesa/mesa/-/merge_requests/46964); the last of linear
      # and implicit that the compositor lists won, now linear does
      wlvncc = prev.wlvncc.overrideAttrs {
        postPatch = ''
          substituteInPlace src/main.c --replace-fail \
            'case DRM_FORMAT_MOD_INVALID:' \
            'case DRM_FORMAT_MOD_INVALID:
              if (dmabuf_modifier == DRM_FORMAT_MOD_LINEAR)
                break;
              // fallthrough'
        '';
      };

      nirimap = prev.rustPlatform.buildRustPackage {
        pname = "nirimap";
        version = "0.3.0";
        src = inputs.nirimap;
        cargoLock.lockFile = "${inputs.nirimap}/Cargo.lock";
        nativeBuildInputs = [
          prev.pkg-config
          prev.wrapGAppsHook4
        ];
        buildInputs = [
          prev.gtk4
          prev.gtk4-layer-shell
        ];
      };
      todo = prev.writers.writePython3Bin "todo" {
        # black-formatted: long lines, line breaks before binary operators
        flakeIgnore = [
          "E501"
          "W503"
        ];
      } (builtins.readFile ./todo.py);

      vimPlugins = prev.vimPlugins // {
        # an image gives way to its source under the cursor, but kept the lines it had no rows
        # for hidden
        snacks-nvim = prev.vimPlugins.snacks-nvim.overrideAttrs (old: {
          postPatch = old.postPatch or "" + ''
            substituteInPlace lua/snacks/image/placement.lua \
              --replace-fail 'e.conceal = nil' 'e.conceal, e.conceal_lines = nil, nil'
          '';
        });
      };
    };

  # 0.7.0, which bgm5's llama.cpp patch (noncausal_suffix) is made against;
  # drop once nixpkgs-unstable-slow has it
  llamaCpp =
    _: prev:
    lib.genAttrs [ "llama-cpp" "llama-cpp-rocm" "llama-cpp-vulkan" ] (
      name:
      prev.${name}.overrideAttrs (old: {
        version = "0.7.0";
        src = old.src.override { hash = "sha256-pEDYgI3AMTU+cekvRX7NNt5wddznydQSNuerswvEpsA="; };
        patches = [ ];
        npmDepsHash = "sha256-hqYzdp1FwPhYkBP278fQXgY9NCKB6Q3P6Gko7BfP0m0=";
        disabledTests = old.disabledTests ++ [ "test-llama-context-model" ];
      })
    );

  # bgm5 uploads slowly: fetch big prebuilt binaries from upstream and wrap them locally,
  # instead of substituting from (or building on) bgm5; only for versioned download URLs
  upstreamOnly =
    _: prev:
    let
      local =
        drv:
        drv.overrideAttrs {
          allowSubstitutes = false;
          preferLocalBuild = true;
        };
      upstream = fetchurl: a: fetchurl (a // { derivationArgs.allowSubstitutes = false; });
    in
    lib.genAttrs [ "claude-code" "codex" "chatgpt" "claude-desktop" ] (
      name:
      local (
        prev.${name}.override (o: {
          fetchurl = upstream o.fetchurl;
        })
      )
    );
in
lib.composeManyExtensions [
  overrides
  llamaCpp
  flakes
  upstreamOnly
  inputs.self.overlays.agent-job
  inputs.self.overlays.ancs4linux
  inputs.self.overlays.app-store-connect-cli
  inputs.self.overlays.figtree
  inputs.self.overlays.fleet
  inputs.self.overlays.niri
  inputs.self.overlays.nx-studio
  inputs.self.overlays.pass-secret-service-rs
  inputs.self.overlays.qev
  inputs.self.overlays.tamron-lens-control
  inputs.self.overlays.typst-eq
  inputs.self.overlays.vim-plugins
  inputs.self.overlays.wvkbd
  inputs.flashback.overlays.default
  inputs.neovim-nightly-overlay.overlays.default
]
