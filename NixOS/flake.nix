# Unified flake.nix for the four hosts, all btrfs: CRUCIAL-SSD, X299-SSD, M90aPro, PortableSSD
{
  description = "NixOS configuration";

  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";
    grub2-themes.url = "github:vinceliuice/grub2-themes";
    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    winapps = {
      # git+file at a branch, not path: -- a path: input hashes the whole folder,
      # .git included, so any git command in winapps (even `git status`
      # refreshing its index) broke flake.lock's hash (2026-11-03).  This reads
      # the COMMITTED tree of main only: commit winapps changes, then
      # `nix flake update winapps`.
      url = "git+file:///home/thinky/Projects/winapps?ref=main";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    djvu2pdf = {
      url = "github:dragonleopardpig/djvu2pdf";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # pdf-prep lives in its own repo now; this config consumed a ~575 line
    # embedded copy until 2026-08-30. Edit it there, not here.
    pdf-prep = {
      url = "github:dragonleopardpig/pdf-prep";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    minder-src = {
      url = "github:dragonleopardpig/Minder/latex-inline-shapes";
      flake = false;
    };
    formulaocr-offline = {
      url = "github:dragonleopardpig/formulaocr-offline";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    emacs-minder = {
      url = "github:dragonleopardpig/Projects?dir=emacs-minder";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    elephant.url = "github:abenz1267/elephant";
    walker = {
      url = "github:abenz1267/walker";
      inputs.elephant.follows = "elephant";
    };
    noctalia-suite.url = "path:./noctalia";
    noctalia-rclone-control = {
      url = "github:dragonleopardpig/noctalia-rclone-control";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # Opt-in root wiping (modules/impermanence.nix); only PortableSSD enables it.
    impermanence = {
      url = "github:nix-community/impermanence";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.home-manager.follows = "home-manager";
    };
    # No nixpkgs follows: modules/hyprfm.nix builds HyprFM through its overlay
    # against OUR nixpkgs (same Qt as the desktop); hyprfm's own nixpkgs pin is
    # only where its overlay takes zig_0_17 (build-time, for the built-in
    # terminal) while our nixpkgs has none.
    hyprfm.url = "github:dragonleopardpig/hyprfm";
    # The nixpkgs before the 2026-11 update, for what that update removed and nothing
    # replaces like for like (localOverlay): AGS v2 + Astal (the fallback Hyprland + AGS
    # desktop keeps the builds it ran on; AGS's own v2.3.0 flake pins an older Astal) and
    # FUSE 2's library (the MEGAcmd runner from a Debian package may link libfuse.so.2).
    nixpkgs-legacy.url = "github:nixos/nixpkgs/1c3fe55ad329cbcb28471bb30f05c9827f724c76";
  };

  outputs = inputs@{ nixpkgs, home-manager, disko, ... }:
    let
      # Our patches and overrides on nixpkgs packages.
      patchOverlay = final: prev: {
        # Minder fork with local image-to-LaTeX recognition and inline Pango
        # formula shapes.  The non-flake input keeps the exact source revision
        # in flake.lock while allowing the fork to retain its upstream build.
        minder = prev.minder.overrideAttrs (old: {
          version = "2.0.9-inline-pango";
          src = inputs.minder-src;
          patches = [ ];
        });

        # Drop yt-dlp's deno (=> rusty-v8) dependency. The JS runtime is only
        # needed for full YouTube extractor support since 2025.11.12; without
        # it yt-dlp still works for everything we use it for, and we avoid
        # building rusty-v8 from source when cache.nixos.org doesn't have it.
        yt-dlp = prev.yt-dlp.override { javascriptSupport = false; };

        pinta = prev.pinta.overrideAttrs (old: {
          dotnetRuntimeDeps = old.dotnetRuntimeDeps ++ [ (prev.lib.getLib prev.pango) ];
        });

        # A reload (SIGUSR2, which Noctalia sends for a theme change, or Ctrl+R) restored
        # shown_boxes but not the boxes actually drawn: after 1-5 toggled a box, its
        # space came back unpainted, full of old text.  btop-cuda builds from this btop.
        btop = prev.btop.overrideAttrs (old: {
          patches = (old.patches or [ ]) ++ [ ./patches/btop-reload-shown-boxes.patch ];
        });

        swappy = prev.swappy.overrideAttrs (old: {
          patches = (old.patches or [ ]) ++ [
            ./patches/swappy-multi-mime-clipboard.patch
            ./patches/swappy-save-as-dialog.patch
          ];
        });

        # Enable PNG clipboard translation in FreeRDP WinPR so FreeRDP can translate
        # between Linux image/png and Windows CF_DIB (bitmap) in both directions:
        # pasting Linux screenshots into Windows (Paint, Office) and Windows images into Linux.
        freerdp = prev.freerdp.overrideAttrs (old: {
          patches = (old.patches or [ ]) ++ [
            ./patches/freerdp-cliprdr-png-target.patch
          ];
          buildInputs = (old.buildInputs or [ ]) ++ [ prev.libpng ];
          cmakeFlags = (old.cmakeFlags or [ ]) ++ [
            "-DWINPR_UTILS_IMAGE_PNG=ON"
          ];
        });

        # Add a native two-page (book spread) mode to Sioyek. Upstream already
        # has the layout + toggle_two_page_mode command but ships it unbound and
        # with no way to start in it; the patch binds Ctrl+d, adds a
        # startup_two_page_mode config option, and keeps rectangle snapshots
        # aligned when both pages are visible. Source patch tracked in
        # ~/Projects/sioyek (fork of ahrm/sioyek) for upstreaming.
        sioyek = prev.sioyek.overrideAttrs (old: {
          patches = (old.patches or [ ]) ++ [
            ./patches/sioyek-dual-page.patch
            # Native DjVu, via a DjVuLibre-backed fz_document_handler. Generated
            # from ~/Projects/sioyek commit 3e471bd6. pkg-config is required or
            # the .pro's packagesExist(ddjvuapi) guard silently fails and you get
            # a Sioyek that builds fine and still cannot open a DjVu.
            ./patches/sioyek-native-djvu.patch
            # Everything from ~/Projects/sioyek's feature/reader-enhancements
            # branch, as one patch: persistent rectangle annotations, note boxes
            # that can be edited in place, moved and resized, per-note color and
            # border width, curved arrows that snap to the note's eight handles,
            # keyboard note colors from the a-z palette, a searchable list of
            # effective key bindings, exact-first command palette matching,
            # opening config files with a text editor, native LaTeX for inline
            # $...$ and display $$...$$ math, one unified note/rectangle object,
            # and the correctness fixes found auditing all of the above.
            #
            # This replaces the eleven separate note patches plus the audit-fix
            # patch. They were generated at different times from different branch
            # states and had drifted apart, so `patch` was applying some hunks
            # with fuzz — i.e. ignoring context and guessing the location.
            # Regenerate this file against the *materialised* tree (nixpkgs
            # source + dual-page + native-djvu, edited, then `diff -ruN`) and
            # always dry-run with `patch -p1 -F0` before committing. Note that
            # this nixpkgs snapshot is older than the branch's base, so branch
            # code touching newer upstream (e.g. db_mutex) does not transfer.
            # 2026-11: all eleven sioyek patches rebased from nixpkgs' source
            # a0650b5a (2026-04-08) onto 1e2f8037 (2026-11-04) with git rebase
            # (patches/README.md, "After a nixpkgs update").
            ./patches/sioyek-reader-enhancements.patch
            ./patches/sioyek-reader-performance-selection.patch
            ./patches/sioyek-file-picker-navigation.patch
            # A note drawn as a curly brace rather than a rectangle, for
            # gathering a few lines rather than boxing them in.
            ./patches/sioyek-note-brace.patch
            ./patches/sioyek-annotation-opacity.patch
            ./patches/sioyek-fuzzy-file-matching.patch
            ./patches/sioyek-lettered-section-references.patch
            ./patches/sioyek-reference-generalization.patch
            # Built-in copy_screenshot_to_clipboard offered only image/png;
            # also offer image/bmp for Windows RDP (WinApps) / Wine compatibility.
            ./patches/sioyek-clipboard-bmp.patch
            ./patches/sioyek-outline-title-padding.patch
            ./patches/sioyek-ask-ai.patch
          ];
          nativeBuildInputs = (old.nativeBuildInputs or [ ]) ++ [ prev.pkg-config ];
          # final, not prev: the jkqtplotter below is patched in this same
          # overlay, and prev.* would silently pick up the unpatched one.
          buildInputs = (old.buildInputs or [ ]) ++ [ prev.djvulibre final.jkqtplotter ];
          qmakeFlags = (old.qmakeFlags or [ ]) ++ [
            "DEFINES+=SIOYEK_JKQT_MATHTEXT_SUPPORT"
          ];
        });

        # Four places where JKQTMathText's typesetting falls short of TeX's, all
        # of them visible when a formula is set beside the same one from a TeX
        # renderer. Sioyek's note LaTeX is the only consumer here.
        #
        # Rules: every rule -- fraction and matrix rules, radicals, decorations
        # like \vec and \overline, boxes, and the delimiters that \left..\right
        # build -- is drawn with a pen whose width is the font's underline
        # thickness. A text family such as Latin Modern Roman reports about
        # 2.8% of the font size there, under TeX's default rule thickness of
        # 0.04em, so the strokes come out light.
        #
        # Curly braces: the height of a \left\{ follows its contents, but its
        # width comes from a font metric and grows only with the square root of
        # the oversize factor, and the stem of the filled outline is simply the
        # text rule thickness. A brace around a two-line block therefore comes
        # out as a hairline a third of the width TeX gives it. TeX picks a wider
        # delimiter variant as the content grows and then extends that one, so
        # both now scale with the brace and saturate.
        #
        # Operator spacing: a math operator is padded by a factor of its own
        # glyph, which leaves a wide relation such as \leq or a multi-letter
        # name such as \cos with almost no room. TeX inserts a fixed skip that
        # does not depend on the glyph, 3mu next to an operator and 5mu next to
        # a relation.
        #
        # aligned/align: parsed as a plain matrix with an empty column spec, so
        # every column is left aligned and each \& gets the generic matrix
        # column separation. amsmath numbers the columns in pairs, right then
        # left -- that is what stacks the relation signs of successive lines --
        # and the \& inside a pair is an alignment point that adds no space.
        jkqtplotter = prev.jkqtplotter.overrideAttrs (old: {
          patches = (old.patches or [ ]) ++ [
            ./patches/jkqtplotter-tex-metrics.patch
          ];
        });

        # These four live in pythonPackagesExtensions rather than the top level
        # so the modules land in python3Packages: the scripts are invoked as
        # `python -m sioyek.<name>`, which needs them importable by a python
        # from python3.withPackages, not merely present in the profile.
        pythonPackagesExtensions = (prev.pythonPackagesExtensions or [ ]) ++ [
          (pyfinal: pyprev: {
            # undetected-chromedriver downloads a chromedriver at runtime and
            # executes it. A binary fetched from the internet has no dynamic
            # loader on NixOS, so PyPaperBot's Google Scholar path would die the
            # moment it opened a browser. The patch makes it take the driver
            # named by NIX_CHROMEDRIVER instead -- set in the wrapper below to
            # the nixpkgs chromedriver, which matches the chromium installed
            # beside it. It is still copied somewhere writable first, because
            # the library byte-patches the binary to evade detection.
            undetected-chromedriver = pyprev.undetected-chromedriver.overridePythonAttrs (old: {
              patches = (old.patches or [ ]) ++ [
                ./patches/undetected-chromedriver-use-system-driver.patch
              ];
              # The package installs no executable, so a wrapper could not
              # carry the variable: bake the path in as the default instead.
              postPatch = (old.postPatch or "") + ''
                substituteInPlace undetected_chromedriver/patcher.py \
                  --replace-fail "@NIX_CHROMEDRIVER@" "${final.chromedriver}/bin/chromedriver"
              '';
            });

          # Three small pure-Python packages that nixpkgs does not carry, needed
          # only so sioyek-python-extensions' paper_downloader.py can run.
          pychainedproxy = pyfinal.buildPythonPackage rec {
            pname = "pychainedproxy";
            version = "1.3";
            src = pyfinal.fetchPypi {
              inherit pname version;
              hash = "sha256-CA8BP21TXtd6nMmBLLvPAoYZXdSEuNHuKGY63rl4FI0=";
            };
            pyproject = true;
            build-system = [ pyfinal.setuptools ];
            propagatedBuildInputs = [ pyfinal.six ];
            doCheck = false;
            pythonImportsCheck = [ "pyChainedProxy" ];
            meta.description = "SOCKS proxy chaining for Python";
          };

          crossref-commons = pyfinal.buildPythonPackage rec {
            pname = "crossref_commons";
            version = "0.0.7";
            src = pyfinal.fetchPypi {
              inherit pname version;
              hash = "sha256-S4rjXUisxP5i2hZiUlOWR35PjHb9sAzULVM0xocTxLY=";
            };
            pyproject = true;
            build-system = [ pyfinal.setuptools ];
            # crossref_commons imports packaging at runtime but does not declare it.
            propagatedBuildInputs = with pyfinal; [ ratelimit requests packaging ];
            doCheck = false;
            pythonImportsCheck = [ "crossref_commons" ];
            meta.description = "Shared Crossref API utilities";
          };

          libgen-api = pyfinal.buildPythonPackage rec {
            pname = "libgen_api";
            version = "1.0.1";
            src = pyfinal.fetchPypi {
              inherit pname version;
              hash = "sha256-9WjbnDD11AvCiO1U46LeGJ0x3/DhqGA6CU0bHrasyeA=";
            };
            pyproject = true;
            build-system = [ pyfinal.setuptools ];
            propagatedBuildInputs = with pyfinal; [ beautifulsoup4 requests lxml ];
            # The declared dependency is the "bs4" stub distribution; the real
            # package is beautifulsoup4, which provides the same import.
            pythonRemoveDeps = [ "bs4" ];
            doCheck = false;
            pythonImportsCheck = [ "libgen_api" ];
            meta.description = "Search client for the Library Genesis catalogue";
          };

          # PyPaperBot declares its whole development environment as runtime
          # dependencies -- pylint, isort, mccabe, wrapt, astroid<=2.5 (2021),
          # idna<3, and HTMLParser, which is Python 2 only and does not install
          # here at all. Its actual imports are far fewer: bs4, crossref_commons,
          # bibtexparser, pandas, pyChainedProxy, selenium and
          # undetected_chromedriver. Supply those and drop the rest.
          #
          # It drives a real browser through undetected-chromedriver, so running
          # it needs a Chrome or Chromium on PATH as well.
          pypaperbot = pyfinal.buildPythonPackage rec {
            pname = "pypaperbot";
            version = "1.4.1";
            pyproject = true;
            build-system = [ pyfinal.setuptools ];
            src = pyfinal.fetchPypi {
              inherit pname version;
              hash = "sha256-O57AAoUETUZRAa2JehH2noJpdh8YnkyHyAwHGrMEluQ=";
            };
            propagatedBuildInputs = with pyfinal; [
              beautifulsoup4
              bibtexparser
              pandas
              numpy
              requests
              selenium
              undetected-chromedriver
              pyfinal.crossref-commons
              pyfinal.pychainedproxy
            ];
            pythonRemoveDeps = [
              "astroid" "HTMLParser" "idna" "isort" "mccabe" "pylint" "wrapt"
              "lazy-object-proxy" "future" "chardet" "toml" "six" "soupsieve"
              "certifi" "colorama" "pyparsing" "python-dateutil" "pytz" "urllib3"
            ];
            pythonRelaxDeps = true;
            doCheck = false;
            pythonImportsCheck = [ "PyPaperBot" ];
            meta.description = "Command-line tool for downloading scientific papers";
          };

          # ahrm/sioyek-python-extensions, published to PyPI as "sioyek". It drives
          # a *running* Sioyek over its local-socket command interface, so the
          # scripts are run against the instance you already have open.
          #
          # import_annotations is the one that earns its keep: it reads
          # annotations Sioyek did not create (Acrobat's, say) and writes them
          # into shared.db, matching each highlight's stroke colour to a Sioyek
          # highlight type and skipping any it already has. It only reads the
          # PDF, never rewrites it.
          #
          # libgen-api, pyChainedProxy and crossref-commons are packaged above so
          # paper_downloader.py works; it also needs a Chrome or Chromium on PATH,
          # since PyPaperBot drives one through undetected-chromedriver.
          #
          # translate.py is written against googletrans 3.1.0a0, an unmaintained
          # alpha. nixpkgs carries 4.0.2, whose Translator.translate is a
          # coroutine, so calling it the old way yields a coroutine and then
          # fails on .text. postPatch adapts the script instead of pinning a dead
          # release.
          sioyek-python-extensions = pyfinal.buildPythonPackage rec {
            pname = "sioyek";
            version = "0.31.11";
            pyproject = true;

            src = pyfinal.fetchPypi {
              inherit pname version;
              hash = "sha256-KzrwK21CU80rT2Stns3Iuly2+83w6MXPUdTLkqu9S+M=";
            };

            build-system = [ pyfinal.hatchling ];

            dependencies = with pyfinal; [
              pymupdf
              pypdf
              numpy
              pyqt5
              appdirs
              pyperclip
              habanero
              regex
              python-slugify
              googletrans
            ] ++ [
              pyfinal.libgen-api
              pyfinal.pypaperbot
            ];

            # PyPDF2 -- see postPatch. googletrans is supplied at 4.0.2 rather
            # than the pinned dead alpha.
            pythonRemoveDeps = [ "googletrans" "pypdf2" ];

            # PyPDF2 is end-of-life and nixpkgs marks 3.0.1 insecure over six
            # CVEs. Its maintained successor pypdf exposes the same four names
            # these two scripts import -- PdfWriter, PdfReader, PageObject,
            # Transformation -- so use that rather than whitelisting a package
            # with known vulnerabilities or dropping the scripts.
            postPatch = ''
              substituteInPlace src/sioyek/extract_highlights.py src/sioyek/dual_panelify.py \
                --replace-fail "from PyPDF2 import" "from pypdf import"

              # googletrans 4 made translate() a coroutine.
              substituteInPlace src/sioyek/translate.py \
                --replace-fail "import sys" "import asyncio, sys" \
                --replace-fail "translation = translator.translate(text, dest='en')" \
                               "translation = asyncio.run(translator.translate(text, dest='en'))"
            '';


            # Importing the package is the whole smoke test: it is a library plus
            # a set of __main__ scripts, and there is no test suite.
            pythonImportsCheck = [ "sioyek" "sioyek.sioyek" ];
            doCheck = false;

            meta = {
              description = "Python tools and extensions for the Sioyek PDF reader";
              homepage = "https://github.com/ahrm/sioyek-python-extensions";
              license = final.lib.licenses.gpl3Only;
            };
          };

          })
        ];

        # nixpkgs nwg-drawer (0.7.5) preInstall copies desktop-directories +
        # drawer.css to $out/share/nwg-drawer but forgets img/ — the upstream
        # Makefile copies all three. Without img/{lock,sleep,reboot,exit,
        # poweroff}.svg, the power-bar icons fall back to a "?" placeholder.
        # Drop once upstreamed.
        #
        # The patch makes a plain left-click on empty background dismiss the
        # drawer (macOS Launchpad style); upstream only closes on right-click
        # or Escape. Patches only main.go, so the vendorHash is unaffected.
        nwg-drawer = prev.nwg-drawer.overrideAttrs (old: {
          patches = (old.patches or [ ]) ++ [
            ./patches/nwg-drawer-click-outside-to-close.patch
          ];
          preInstall = (old.preInstall or "") + ''
            cp -r img $out/share/nwg-drawer/
          '';
        });

        # Two ProtonVPN tray fixes, both targeted at upstream:
        #   * 0004 re-registers the SNI item when the tray host restarts.
        #     Without it the icon disappears whenever the bar reloads.
        #     Tracked at <https://github.com/ProtonVPN/proton-vpn-gtk-app/pull/157>.
        #   * 0008 makes the DBusMenu GetLayout children spec-conformant
        #     (`av` of variants). The current upstream form is `a(ia{sv}av)`,
        #     which crashes strict DBusMenu readers with a GVariant assertion
        #     the moment the menu is read.
        # Drop both as soon as the equivalent PRs land in nixpkgs's proton-vpn.
        proton-vpn = prev.proton-vpn.overrideAttrs (old: {
          patches = (old.patches or [ ]) ++ [
            ./patches/upstream/0004-reregister-tray-item-when-host-restarts.patch
            ./patches/upstream/0008-dbusmenu-children-as-variants.patch
          ];
        });

        filen-desktop = prev.filen-desktop.overrideAttrs (old: {
          # Our edits (patches/filen-desktop-edit.py): no local crash reporter (a crash once
          # made systemd-coredump stream tens of GB), and tray mode hides the window on Linux
          # (close, minimize, window buttons, a "Hide" tray entry).  Since 3.0.53 the app is
          # packed in resources/app.asar with native parts in app.asar.unpacked: unpack it
          # once into resources/app, which Electron runs the same way, and edit it there.
          postFixup = (old.postFixup or "") + ''
            res=$out/share/filen-desktop/resources
            ${prev.asar}/bin/asar extract "$res/app.asar" "$res/app"
            rm -rf "$res/app.asar" "$res/app.asar.unpacked"
            substituteInPlace "$out/bin/filen-desktop" --replace-fail "$res/app.asar" "$res/app"
            ${prev.python3}/bin/python ${./patches/filen-desktop-edit.py} "$res/app"
          '';
        });

        megasync = prev.megasync.overrideAttrs (old:
          let
            appSrc = prev.fetchFromGitHub {
              owner = "dragonleopardpig";
              repo = "MEGAsync";
              rev = "742448b50a1feb0e23e013b325c65ad9b980d5a0";
              hash = "sha256-UITUrAAfYgoRxVLu9CZixmRlkXoJY3zYfooIE1kjQB4=";
            };
            sdkSrc = prev.fetchFromGitHub {
              owner = "meganz";
              repo = "sdk";
              rev = "de912523770668d323605a2ee280085cd891c2c5";
              hash = "sha256-ySybl03npZDQK71EB7Ezte5/2caLw+xovivp+55hUPw=";
            };
          in {
            version = "6.2.1-742448b";
            src = prev.runCommand "megasync-6.2.1-742448b-source" { } ''
              cp -r ${appSrc} $out
              chmod -R +w $out
              mkdir -p $out/src/MEGASync/mega
              cp -r ${sdkSrc}/. $out/src/MEGASync/mega
              chmod -R +w $out/src/MEGASync/mega
            '';

            patches = (old.patches or [ ]) ++ [
              ./patches/megasync-hyprland.patch
              ./patches/megasync-sync-header-labels.patch
            ];

            postPatch = ''
              substituteInPlace src/MEGASync/mega/cmake/modules/sdklib_libraries.cmake \
                --replace-fail "target_link_libraries(SDKlib PRIVATE ICU::i18n ICU::uc ICU::data)" \
                                "target_link_libraries(SDKlib PUBLIC ICU::i18n ICU::uc ICU::data)" \
                --replace-fail "target_link_libraries(SDKlib PRIVATE ICU::uc ICU::data)" \
                                "target_link_libraries(SDKlib PUBLIC ICU::uc ICU::data)"

              ${prev.python3}/bin/python <<'PY'
              from pathlib import Path
              path = Path("src/MEGASync/CMakeLists.txt")
              text = path.read_text()
              if "find_package(ICU COMPONENTS i18n uc data REQUIRED)" not in text:
                  text = text.replace(
                      "target_link_libraries(MEGAsync",
                      "find_package(ICU COMPONENTS i18n uc data REQUIRED)\n\ntarget_link_libraries(MEGAsync",
                      1,
                  )
              marker = "    Qt5::QuickWidgets"
              replacement = "    Qt5::QuickWidgets\n    ICU::i18n\n    ICU::uc\n    ICU::data"
              if replacement not in text:
                  text = text.replace(marker, replacement, 1)
              path.write_text(text)
              PY

              for file in $(find src/ -type f \( -iname configure -o -iname \*.sh \) ); do
                substituteInPlace "$file" --replace-warn "/bin/bash" "${prev.stdenv.shell}"
              done
            '';

            buildInputs = (old.buildInputs or [ ]) ++ (with prev; [
              dbus
              glib
              gtk3
              libappindicator-gtk3
              libnotify
              libx11
              libxext
              libxfixes
              libxrender
            ]);

            cmakeFlags = (old.cmakeFlags or [ ]) ++ [
              (prev.lib.cmakeBool "ENABLE_ISOLATED_GFX" false)
            ];
          });
      } // import ./packages/desktop-apps.nix prev;

      # The previous nixpkgs (2026-04-27) with the same patches: exactly the builds the
      # system ran before the 2026-11 update, for what that update broke.
      legacyPatched = import inputs.nixpkgs-legacy {
        system = "x86_64-linux";
        config.allowUnfree = true;
        overlays = [ patchOverlay ];
      };

      localOverlay = final: prev: (patchOverlay final prev) // {
        # Gone from nixpkgs in 2026-11 (see nixpkgs-legacy above): AGS v2.3.0 + Astal
        # 2025-11-26, and FUSE 2 (`fuse` is FUSE 3 now).
        inherit (legacyPatched) ags astal;
        fuse2-legacy = legacyPatched.fuse;
        # Gmsh on FLTK 1.4, whose Wayland backend gives it a native window: the desktop
        # runs without Xwayland (modules/x11-on-demand.nix).  FLTK 1.4's Fl_Cairo.H
        # includes <cairo.h> unprefixed, hence the include path.  A package of its own,
        # not an override of `gmsh`: FreeCAD links gmsh, and would be rebuilt with it.
        gmsh-wayland = (prev.gmsh.override { fltk = final.fltk_1_4; }).overrideAttrs (old: {
          buildInputs = old.buildInputs ++ [ final.cairo final.pango.dev final.glib.dev ];
          NIX_CFLAGS_COMPILE = "-I${final.cairo.dev}/include/cairo";
        });
        x11-run = final.callPackage ./packages/x11-run.nix { };
      };

      mkSystem = hostModule: nixpkgs.lib.nixosSystem {
        specialArgs = { inherit inputs; };
        modules = [
          {
            nixpkgs.overlays = [
              inputs.formulaocr-offline.overlays.default
              localOverlay
            ];
          }
          ./configuration.nix
          inputs.noctalia-suite.nixosModules.suite
          hostModule
          disko.nixosModules.disko
          inputs.impermanence.nixosModules.impermanence
          ./modules/impermanence.nix
          ./modules/grub-theme.nix
          ./modules/remote-access.nix
          ./modules/guest.nix
          home-manager.nixosModules.home-manager
          {
            home-manager.backupFileExtension = "bak";
            home-manager.useGlobalPkgs = true;
            home-manager.useUserPackages = true;

            home-manager.users.thinky = {
              imports = [
                ./home.nix
                ./home-personal.nix
                inputs.noctalia-suite.homeManagerModules.suite
              ];
            };
            home-manager.extraSpecialArgs = { inherit inputs; };
            desktop.noctaliaSuite.enable = true;
          }
        ];
      };
      pkgsWithOverlays = import nixpkgs {
        system = "x86_64-linux";
        config.allowUnfree = true;
        overlays = [
          inputs.formulaocr-offline.overlays.default
          localOverlay
        ];
      };
    in {
      # VM test: PortableSSD disk layout + root wipe across two boots.
      checks.x86_64-linux.impermanence = import ./tests/impermanence.nix {
        inherit inputs;
        inherit (nixpkgs) lib;
        pkgs = nixpkgs.legacyPackages.x86_64-linux;
      };
      # The same with CRUCIAL-SSD's settings (swap subvolume, environments
      # kept, pre-switch guard).
      checks.x86_64-linux.impermanence-crucial = import ./tests/impermanence.nix {
        inherit inputs;
        inherit (nixpkgs) lib;
        pkgs = nixpkgs.legacyPackages.x86_64-linux;
        variant = "crucial";
      };
      checks.x86_64-linux.impermanence-x299 = import ./tests/impermanence.nix {
        inherit inputs;
        inherit (nixpkgs) lib;
        pkgs = nixpkgs.legacyPackages.x86_64-linux;
        variant = "x299";
      };
      # VM rehearsal of the CRUCIAL-SSD ext4 -> btrfs migration tool.
      checks.x86_64-linux.crucial-migration = import ./tests/crucial-migration.nix {
        inherit (nixpkgs) lib;
        pkgs = nixpkgs.legacyPackages.x86_64-linux;
      };
      # VM rehearsal of the X299-SSD migration (CRUCIAL-style partitions, staged on
      # another disk, run from M90aPro).
      checks.x86_64-linux.x299-migration = import ./tests/x299-migration.nix {
        inherit (nixpkgs) lib;
        pkgs = nixpkgs.legacyPackages.x86_64-linux;
      };
      # M90aPro: its disko layout (swap partition, LUKS "cryptpool"), then the
      # pool extension onto a second disk across reboots.
      checks.x86_64-linux.impermanence-m90 = import ./tests/impermanence.nix {
        inherit inputs;
        inherit (nixpkgs) lib;
        pkgs = nixpkgs.legacyPackages.x86_64-linux;
        variant = "m90";
      };
      # M90aPro's daily restic backup to the Seagate (hosts/M90aPro/backup.nix).
      checks.x86_64-linux.m90-backup = import ./tests/m90-backup.nix {
        inherit (nixpkgs) lib;
        pkgs = nixpkgs.legacyPackages.x86_64-linux;
      };
      # backup-pool (scripts/backup-pool.py): schedule, retention, summary, and the bar icon's states.
      checks.x86_64-linux.backup-pool = let pkgs = nixpkgs.legacyPackages.x86_64-linux; in
        pkgs.runCommand "backup-pool-checked" { nativeBuildInputs = [ pkgs.python3 ]; } ''
          python3 ${./tests/test-backup-pool.py} ${./scripts/backup-pool.py}
          touch $out
        '';
      # night-look (~/.local/bin/night-look): stays dark on transient output disconnects,
      # restores keyboard lights only when an enabled screen is actually lit, and re-blanks.
      checks.x86_64-linux.night-look = let
        pkgs = nixpkgs.legacyPackages.x86_64-linux;
        nightLookSrc = inputs.self.nixosConfigurations.CRUCIAL-SSD.config.home-manager.users.thinky.home.file.".local/bin/night-look".source;
      in pkgs.runCommand "night-look-checked" {
        nativeBuildInputs = [ pkgs.bash pkgs.coreutils pkgs.util-linux pkgs.gawk pkgs.gnugrep ];
      } ''
        {
          printf '#!%s\n' "$(command -v bash)"
          tail -n +2 ${nightLookSrc}
        } > "$TMPDIR/night-look"
        chmod +x "$TMPDIR/night-look"
        bash ${./tests/test-night-look.sh} "$TMPDIR/night-look"
        touch $out
      '';
      # Kvantum light and dark themes: text on every highlight fill (selected rows,
      # hovered menu items, pressed buttons) reaches WCAG AA against that fill.
      checks.x86_64-linux.kvantum-contrast = let pkgs = nixpkgs.legacyPackages.x86_64-linux; in
        pkgs.runCommand "kvantum-contrast-checked" { nativeBuildInputs = [ pkgs.python3 ]; } ''
          python3 ${./tests/test-kvantum-contrast.py} ${./assets/Kvantum/KvOloNeon-light} ${./assets/Kvantum/KvOloNeon}
          touch $out
        '';
      # Yazi flavor that Noctalia renders from the OLO-Neon palette: every text
      # style readable in both dark and light mode.
      checks.x86_64-linux.yazi-flavor = let
        pkgs = nixpkgs.legacyPackages.x86_64-linux;
        theme = import ./noctalia/suite/theme.nix { inherit pkgs; };
      in
        pkgs.runCommand "yazi-flavor-checked" { nativeBuildInputs = [ pkgs.python3 ]; } ''
          python3 ${./tests/test-yazi-flavor.py} ${theme.palette} ${./noctalia/suite/yazi-flavor.toml}
          touch $out
        '';
      # KDE Partition Manager: kpmcore labels partition blocks in black, so the
      # file-system colours (incl. /etc/xdg overrides) must stay light enough.
      checks.x86_64-linux.partitionmanager-colors = let pkgs = nixpkgs.legacyPackages.x86_64-linux; in
        pkgs.runCommand "partitionmanager-colors-checked" { nativeBuildInputs = [ pkgs.python3 ]; } ''
          tar -xf ${pkgs.kdePackages.partitionmanager.src} --wildcards '*/src/partitionmanager.kcfg'
          python3 ${./tests/test-partitionmanager-colors.py} */src/partitionmanager.kcfg \
            ${./assets/partitionmanager/partitionmanagerrc}
          touch $out
        '';
      # Boot menu: M90aPro Windows first + no countdown; bold GRUB menu font everywhere.
      checks.x86_64-linux.boot-menu = import ./tests/boot-menu.nix {
        inherit (nixpkgs) lib;
        pkgs = nixpkgs.legacyPackages.x86_64-linux;
        configs = inputs.self.nixosConfigurations;
      };
      # chx: login user on M90aPro and CRUCIAL-SSD, not an admin, shared desktop, none of
      # thinky's accounts (modules/user-chx.nix, home-personal.nix).
      checks.x86_64-linux.user-chx = import ./tests/user-chx.nix {
        inherit (nixpkgs) lib;
        pkgs = nixpkgs.legacyPackages.x86_64-linux;
        configs = inputs.self.nixosConfigurations;
      };
      # guest: passwordless visitor on every host, wiped at login and logout;
      # Switch User login screens on VT2/VT3 (modules/guest.nix, noctalia/suite).
      checks.x86_64-linux.user-guest = import ./tests/user-guest.nix {
        inherit (nixpkgs) lib;
        pkgs = nixpkgs.legacyPackages.x86_64-linux;
        configs = inputs.self.nixosConfigurations;
      };
      # btop (patches/btop-reload-shown-boxes.patch): a reload draws every box it makes room for.
      checks.x86_64-linux.btop-reload = let
        pkgs = nixpkgs.legacyPackages.x86_64-linux;
        inherit (pkgs.extend patchOverlay) btop;
      in pkgs.runCommand "btop-reload-checked" { nativeBuildInputs = [ pkgs.tmux ]; } ''
        bash ${./tests/test-btop-reload.sh} ${btop}/bin/btop
        touch $out
      '';
      # seed-desktop-user (scripts/seed-desktop-user.sh): GUI tweaks + wallpapers to another user.
      checks.x86_64-linux.seed-desktop-user = let pkgs = nixpkgs.legacyPackages.x86_64-linux; in
        pkgs.runCommand "seed-desktop-user-checked" { } ''
          bash ${./tests/test-seed-desktop-user.sh} ${./scripts/seed-desktop-user.sh}
          touch $out
        '';
      # Tailscale's traffic goes into the VPN's routing table while the VPN is up and
      # out directly otherwise (scripts/tailscale-via-vpn.sh), on real kernel routing.
      checks.x86_64-linux.tailscale-via-vpn = let pkgs = nixpkgs.legacyPackages.x86_64-linux; in
        pkgs.runCommand "tailscale-via-vpn-checked" { nativeBuildInputs = [ pkgs.iproute2 pkgs.util-linux pkgs.gawk ]; } ''
          bash ${./tests/test-tailscale-via-vpn.sh} ${./scripts/tailscale-via-vpn.sh}
          touch $out
        '';
      # LocalSend hides to the tray on close (scripts/seed-localsend-tray.sh), once, without undoing the user.
      checks.x86_64-linux.seed-localsend-tray = let pkgs = nixpkgs.legacyPackages.x86_64-linux; in
        pkgs.runCommand "seed-localsend-tray-checked" { nativeBuildInputs = [ pkgs.jq ]; } ''
          bash ${./tests/test-seed-localsend-tray.sh} ${./scripts/seed-localsend-tray.sh}
          touch $out
        '';
      # Check the udiskie GTK dialog against the generated desktop configuration.
      checks.x86_64-linux.udiskie-dialog = let
        pkgs = nixpkgs.legacyPackages.x86_64-linux;
        suite = inputs.noctalia-suite.packages.x86_64-linux;
        home = inputs.self.nixosConfigurations.CRUCIAL-SSD.config.home-manager.users.thinky;
        udiskie = home.services.udiskie.package;
      in pkgs.runCommand "udiskie-dialog-checked" {
        nativeBuildInputs = [
          pkgs.gobject-introspection pkgs.xvfb-run suite.noctalia
          (pkgs.python3.withPackages (ps: [ ps.pygobject3 ]))
        ];
        buildInputs = [ pkgs.gtk3 ];
      } ''
        export HOME="$TMPDIR" XDG_CONFIG_HOME="$TMPDIR/config" GSETTINGS_BACKEND=memory
        export GTK_THEME="${home.gtk.theme.name}"
        export XDG_DATA_DIRS="${home.gtk.theme.package}/share:$XDG_DATA_DIRS"
        export GDK_PIXBUF_MODULE_FILE="${pkgs.librsvg}/lib/gdk-pixbuf-2.0/2.10.0/loaders.cache"
        export PYTHONPATH=${udiskie}/${pkgs.python3.sitePackages}
        xvfb-run -a python3 ${./tests/test-udiskie-dialog.py} ${suite.suiteConfig}
        touch $out
      '';

      # Subtitles on/off button, right-click tick and key v in mpv and Luciole's player (scripts/mpv-subtitles.lua), with the settings home.nix writes.
      checks.x86_64-linux.mpv-subtitles = let
        pkgs = nixpkgs.legacyPackages.x86_64-linux;
        files = inputs.self.nixosConfigurations.CRUCIAL-SSD.config.home-manager.users.thinky.xdg.configFile;
        config = pkgs.linkFarm "mpv-config" (map (name: { inherit name; path = files."mpv/${name}".source; })
          [ "input.conf" "script-opts/uosc.conf" "scripts/subtitles.lua" ]);
      in pkgs.runCommand "mpv-subtitles-checked" { nativeBuildInputs = [ pkgs.python3 pkgs.mpv-unwrapped pkgs.ffmpeg-headless ]; } ''
        python3 ${./tests/test-mpv-subtitles.py} ${config}
        touch $out
      '';
      checks.x86_64-linux.desktop-update = let
        pkgs = pkgsWithOverlays;
        wrap = import ./packages/updating-desktop.nix { inherit pkgs nixpkgs; };
        claude = wrap pkgs.claude-desktop;
        codex = wrap pkgs.chatgpt;
        ide = wrap pkgs.antigravity-ide;
        services = inputs.self.nixosConfigurations.CRUCIAL-SSD.config.systemd.user.services;
      in pkgs.runCommand "desktop-update-checked" {
        nativeBuildInputs = [ pkgs.python3 pkgs.desktop-file-utils pkgs.jq ];
      } ''
        export HOME=$TMPDIR
        python3 -I ${./tests/test-desktop-update.py} ${./scripts/desktop-update}
        for dir in ${claude} ${codex} ${ide}; do
          desktop-file-validate "$dir"/share/applications/*.desktop
        done
        grep -Fx 'Exec=claude-desktop %U' ${claude}/share/applications/com.anthropic.Claude.desktop
        grep -Fx 'Exec=chatgpt %U' ${codex}/share/applications/chatgpt.desktop
        grep -Fx 'Exec=antigravity-ide %F' ${ide}/share/applications/antigravity-ide.desktop
        # Recreate the system profile in the sandbox. The portal and the
        # chooser must both resolve these handlers without the shell PATH.
        mkdir -p sw/bin sw/share/applications
        for dir in ${claude} ${codex} ${ide}; do
          ln -s "$dir"/bin/* sw/bin/
          cp "$dir"/share/applications/*.desktop sw/share/applications/
        done
        update-desktop-database sw/share/applications
        checkHandler() {
          LC_ALL=C XDG_DATA_DIRS="$PWD/sw/share" PATH="$portalPath" \
            ${pkgs.glib.bin}/bin/gio mime "x-scheme-handler/$1" | grep -F "Default application" | grep -F "$2"
        }
        for servicePath in "${services.xdg-desktop-portal.environment.PATH}" \
                           "${services.xdg-desktop-portal-gtk.environment.PATH}"; do
          portalPath=$(echo "$servicePath" | sed "s|/run/current-system/sw|$PWD/sw|g")
          checkHandler claude com.anthropic.Claude.desktop
          checkHandler codex chatgpt.desktop
          checkHandler antigravity-ide antigravity-ide-url-handler.desktop
        done
        ${claude}/bin/claude-desktop --version | grep -Fx '${pkgs.claude-desktop.version}'
        ${codex}/bin/chatgpt --version | grep -Fx '${pkgs.chatgpt.version}'
        ${ide}/bin/antigravity-ide --version
        jq -e '.ideVersion == "${pkgs.antigravity-ide.version}"' \
          ${ide}/lib/antigravity-ide/resources/app/product.json
        touch $out
      '';

      # Claude Code hook that keeps long pytest output out of the conversation.
      checks.x86_64-linux.claude-test-output-hook = let pkgs = nixpkgs.legacyPackages.x86_64-linux; in
        pkgs.runCommand "claude-test-output-hook-checked" { nativeBuildInputs = [ pkgs.python3 ]; } ''
          HOOK_SCRIPT=${./scripts/claude-test-output-hook.py} python3 ${./tests/test-claude-test-output-hook.py}
          touch $out
        '';
      # Google Drive tray: live rclone progress (scripts/gdrive-sync.py) with a real throttled rclone job.
      checks.x86_64-linux.gdrive-progress = let pkgs = nixpkgs.legacyPackages.x86_64-linux; in
        pkgs.runCommand "gdrive-progress-checked" { nativeBuildInputs = [ pkgs.python3 pkgs.rclone ]; } ''
          python3 ${./tests/test-gdrive-progress.py} ${./scripts/gdrive-sync.py}
          touch $out
        '';
      # Drive sync scripts never resurrect or mass-delete files (audit 2026-12-22).
      checks.x86_64-linux.sync-safety = let pkgs = nixpkgs.legacyPackages.x86_64-linux; in
        pkgs.runCommand "sync-safety-checked" { nativeBuildInputs = [ pkgs.python3 pkgs.rclone ]; } ''
          python3 ${./tests/test-sync-safety.py} ${./scripts/gdrive-sync.py}
          python3 ${./tests/test-sync-safety.py} ${./scripts/protondrive-sync.py}
          touch $out
        '';
      # Failed-rebuild hand-off: declines by default and never skips agy's permissions.
      checks.x86_64-linux.rebuild-agent = let pkgs = nixpkgs.legacyPackages.x86_64-linux; in
        pkgs.runCommand "rebuild-agent-checked" { } ''
          bash ${./scripts/test-rebuild-agent.sh} ${./scripts/rebuild-agent.sh}
          touch $out
        '';
      # VM rehearsal of the M90aPro ext4 -> btrfs migration tool.
      checks.x86_64-linux.m90-migration = import ./tests/m90-migration.nix {
        inherit inputs;
        inherit (nixpkgs) lib;
        pkgs = nixpkgs.legacyPackages.x86_64-linux;
      };
      # GRUB theme assets (2K, minimal fonts) and grub-wallpaper cycling logic.
      checks.x86_64-linux.grub-wallpaper =
        let
          pkgs = nixpkgs.legacyPackages.x86_64-linux;
          m90Cfg = inputs.self.nixosConfigurations.M90aPro.config;
          themeDir = m90Cfg.boot.loader.grub.theme;
          grubWallpaper = pkgs.lib.findFirst
            (p: (p.name or "") == "grub-wallpaper")
            (throw "grub-wallpaper package missing from M90aPro environment.systemPackages")
            m90Cfg.environment.systemPackages;
        in
        pkgs.runCommand "grub-wallpaper-checked" {
          nativeBuildInputs = [ pkgs.file pkgs.gnugrep pkgs.diffutils pkgs.findutils ];
        } ''
          set -euo pipefail
          gw="${grubWallpaper}/bin/grub-wallpaper"
          test -x "$gw"

          # 1. Verify bundled 2K wallpapers and baseline JPEGs
          for f in 00-stylish.jpg 01-tela.jpg 02-vimix.jpg 03-whitesur.jpg; do
            test -f "${themeDir}/backgrounds/$f"
            info=$(file -b "${themeDir}/backgrounds/$f")
            echo "$f: $info"
            echo "$info" | grep -q "JPEG image data"
            echo "$info" | grep -q "baseline"
            echo "$info" | grep -q "2560x1440"
          done

          # 2. Verify theme.txt fonts and minimal .pf2 font set (no unifont)
          # menu font: DejaVu Sans Bold 28 (boldMenuFont; GRUB fonts are 1-bit)
          grep -q "DejaVu Sans Bold 28" "${themeDir}/theme.txt"
          if grep -q "DejaVu Sans Regular" "${themeDir}/theme.txt"; then
            echo "theme.txt still names the thin DejaVu Sans Regular" >&2; exit 1
          fi
          grep -q "Terminus Regular 18" "${themeDir}/theme.txt"
          test -f "${themeDir}/dejavu_sans_bold_28.pf2"
          test ! -e "${themeDir}/dejavu_sans_24.pf2"
          test -f "${themeDir}/terminus-18.pf2"
          test -z "$(find "${themeDir}" -maxdepth 1 -name 'unifont-*.pf2')"

          # 3. Exercise grub-wallpaper CLI in a temporary boot dir
          fakeboot="$TMPDIR/fakeboot"
          mkdir -p "$fakeboot"
          cp -r --no-preserve=mode,ownership "${themeDir}" "$fakeboot/theme"

          "$gw" sync --boot-dir "$fakeboot"
          test "$(cat "$fakeboot/grub/wallpaper-index")" = "0"
          cmp -s "$fakeboot/theme/background.jpg" "$fakeboot/theme/backgrounds/00-stylish.jpg"

          "$gw" next --boot-dir "$fakeboot"
          test "$(cat "$fakeboot/grub/wallpaper-index")" = "1"
          cmp -s "$fakeboot/theme/background.jpg" "$fakeboot/theme/backgrounds/01-tela.jpg"

          "$gw" next --boot-dir "$fakeboot"
          test "$(cat "$fakeboot/grub/wallpaper-index")" = "2"
          cmp -s "$fakeboot/theme/background.jpg" "$fakeboot/theme/backgrounds/02-vimix.jpg"

          "$gw" next --boot-dir "$fakeboot"
          test "$(cat "$fakeboot/grub/wallpaper-index")" = "3"
          cmp -s "$fakeboot/theme/background.jpg" "$fakeboot/theme/backgrounds/03-whitesur.jpg"

          "$gw" next --boot-dir "$fakeboot"
          test "$(cat "$fakeboot/grub/wallpaper-index")" = "0"
          cmp -s "$fakeboot/theme/background.jpg" "$fakeboot/theme/backgrounds/00-stylish.jpg"

          "$gw" set whitesur --boot-dir "$fakeboot"
          test "$(cat "$fakeboot/grub/wallpaper-index")" = "3"
          cmp -s "$fakeboot/theme/background.jpg" "$fakeboot/theme/backgrounds/03-whitesur.jpg"

          cp --no-preserve=mode,ownership "$fakeboot/theme/backgrounds/00-stylish.jpg" "$fakeboot/theme/background.jpg"
          "$gw" sync --boot-dir "$fakeboot"
          test "$(cat "$fakeboot/grub/wallpaper-index")" = "3"
          cmp -s "$fakeboot/theme/background.jpg" "$fakeboot/theme/backgrounds/03-whitesur.jpg"

          printf 'garbage\n' > "$fakeboot/grub/wallpaper-index"
          "$gw" sync --boot-dir "$fakeboot"
          test "$(cat "$fakeboot/grub/wallpaper-index")" = "0"
          cmp -s "$fakeboot/theme/background.jpg" "$fakeboot/theme/backgrounds/00-stylish.jpg"

          "$gw" next --boot-dir "$fakeboot"
          test "$(cat "$fakeboot/grub/wallpaper-index")" = "1"
          cmp -s "$fakeboot/theme/background.jpg" "$fakeboot/theme/backgrounds/01-tela.jpg"

          status_out=$("$gw" status --boot-dir "$fakeboot")
          echo "$status_out"
          echo "$status_out" | grep -q "tela"

          touch "$out"
        '';

      # X299 Desktop (external SSD clone); btrfs since 2026-11-22 (hosts/X299-SSD/MIGRATE.md)
      nixosConfigurations.X299-SSD = mkSystem ./hosts/X299-SSD;

      # Crucial 1TB External SSD (identical to X299-SSD); btrfs since 2026-11-20
      nixosConfigurations.CRUCIAL-SSD = mkSystem ./hosts/Crucial-SSD;

      # M90aPro Laptop Configuration
      nixosConfigurations.M90aPro = mkSystem ./hosts/M90aPro;

      # Portable SSD — boots on any x86_64 UEFI machine
      nixosConfigurations.PortableSSD = mkSystem ./hosts/PortableSSD;

      # Standalone home-manager configurations (optional)
      homeConfigurations."thinky@M90aPro" = home-manager.lib.homeManagerConfiguration {
        pkgs = pkgsWithOverlays;
        extraSpecialArgs = { inherit inputs; scrambleHostName = "M90aPro"; };
        modules = [
          ./home.nix
          ./home-personal.nix
          { home.username = "thinky"; home.homeDirectory = "/home/thinky"; }
        ];
      };
    };
}
