{-# LANGUAGE OverloadedStrings #-}
-----------------------------------------------------------------------------
-- | The miso CLI's website: one page, which this program (a native MicroHs
-- program: miso run) renders with miso's views to public/index.html, with
-- no JavaScript.  build.sh makes the whole site: public/, with static/.
-----------------------------------------------------------------------------
module Main where
-----------------------------------------------------------------------------
import qualified Data.ByteString.Lazy as L
import           Data.Char (isAlpha, isAlphaNum, isDigit)
import           Data.List (isPrefixOf, isSuffixOf, stripPrefix)
-----------------------------------------------------------------------------
import           Miso (View, text)
import qualified Miso.Html.Element as H
import qualified Miso.Html.Property as P
import           Miso.Html.Render (toHtml)
import           Miso.Property (textProp)
import           Miso.String (MisoString, ms)
-----------------------------------------------------------------------------
type Html = View () () () ()
-----------------------------------------------------------------------------
-- | The page, with the tool's version (src/Miso/CLI/Util.hs's).
main :: IO ()
main = do
  util <- readFile "../src/Miso/CLI/Util.hs"
  case [ takeWhile (/= '"') v | l <- lines util, Just v <- [stripPrefix "version = \"" l] ] of
    v : _ -> L.writeFile "public/index.html" (toHtml (page v))
    [] -> ioError (userError "no version = \"...\" in src/Miso/CLI/Util.hs")
-----------------------------------------------------------------------------
repo, manual, site, installCommand :: MisoString
repo = "https://github.com/haskell-miso/cli"
manual = repo <> "/blob/main/docs/manual.md"
site = "https://cli.haskell-miso.org/"
installCommand = "curl -fsSL https://haskell-miso.org/download | sh"
-----------------------------------------------------------------------------
description :: MisoString
description =
  "The miso CLI builds miso apps with one binary: the MicroHs compiler and \
  \MicroCabal built in, live reload, type checking on save, and packages \
  \from Hackage at Stackage versions. For WebAssembly, JavaScript, native \
  \programs, and iOS, Android and HarmonyOS with Lynx."
-----------------------------------------------------------------------------
-- | The link previews' card (static/og-image.png, 1200x630), by its full URL.
card, cardAlt :: MisoString
card = site <> "og-image.png"
cardAlt = "miso's lambda over the words: the miso toolchain, in one binary; and the install command."
-----------------------------------------------------------------------------
page :: String -> [Html]
page version =
  [ H.doctype_
  , H.html_ [ P.lang_ "en" ]
    [ H.head_ []
      [ H.meta_ [ P.charset_ "utf-8" ]
      , H.script_ [] themeScript
      , H.meta_ [ P.name_ "viewport", P.content_ "width=device-width, initial-scale=1" ]
      , H.title_ [] [ "miso CLI: the miso toolchain, in one binary" ]
      , H.meta_ [ P.name_ "description", P.content_ description ]
      , H.link_ [ P.rel_ "canonical", P.href_ site ]
      , H.meta_ [ textProp "property" "og:title", P.content_ "miso CLI" ]
      , H.meta_ [ textProp "property" "og:description", P.content_ description ]
      , H.meta_ [ textProp "property" "og:url", P.content_ site ]
      , H.meta_ [ textProp "property" "og:type", P.content_ "website" ]
      , H.meta_ [ textProp "property" "og:site_name", P.content_ "miso CLI" ]
      , H.meta_ [ textProp "property" "og:image", P.content_ card ]
      , H.meta_ [ textProp "property" "og:image:type", P.content_ "image/png" ]
      , H.meta_ [ textProp "property" "og:image:width", P.content_ "1200" ]
      , H.meta_ [ textProp "property" "og:image:height", P.content_ "630" ]
      , H.meta_ [ textProp "property" "og:image:alt", P.content_ cardAlt ]
      , H.meta_ [ P.name_ "twitter:card", P.content_ "summary_large_image" ]
      , H.meta_ [ P.name_ "twitter:site", P.content_ "@haskell_miso" ]
      , H.meta_ [ P.name_ "twitter:title", P.content_ "miso CLI" ]
      , H.meta_ [ P.name_ "twitter:description", P.content_ description ]
      , H.meta_ [ P.name_ "twitter:image", P.content_ card ]
      , H.meta_ [ P.name_ "twitter:image:alt", P.content_ cardAlt ]
      -- haskell-miso.org's icons
      , H.link_ [ P.rel_ "icon", P.href_ "favicon.svg", P.type_ "image/svg+xml" ]
      , H.link_ [ P.rel_ "icon", P.href_ "favicon-32.png", P.type_ "image/png", textProp "sizes" "32x32" ]
      , H.link_ [ P.rel_ "icon", P.href_ "favicon.png", P.type_ "image/png", textProp "sizes" "64x64" ]
      , H.link_ [ P.rel_ "apple-touch-icon", P.href_ "apple-touch-icon.png", textProp "sizes" "180x180" ]
      , H.link_
        [ P.rel_ "stylesheet"
        , P.href_ "https://fonts.googleapis.com/css2?family=Inter:wght@400;500;600;700;800&family=JetBrains+Mono:wght@400;500;700&display=swap"
        ]
      , H.link_ [ P.rel_ "stylesheet", P.href_ "style.css" ]
      ]
    , H.body_ []
      [ topbar version
      , H.main_ []
        [ hero version
        , inside
        , targets
        , misoYml
        , commands
        , templates
        , install
        ]
      , footer
      , H.script_ [ P.src_ "copy.js" ] ""
      , H.script_ [ P.src_ "theme.js" ] ""
      ]
    ]
  ]
-----------------------------------------------------------------------------
topbar :: String -> Html
topbar version =
  H.header_ [ P.class_ "topbar" ]
  [ H.a_ [ P.class_ "brand", P.href_ "./" ]
    [ H.span_ [ P.class_ "mark" ] []  -- the lambda, in the text's colour
    , H.span_ [] [ "miso CLI" ]
    ]
  , H.span_ [ P.class_ "version" ] [ text (ms ("v" ++ version)) ]
  , H.nav_ []
    [ H.a_ [ P.class_ "wide", P.href_ "#commands" ] [ "Commands" ]
    , H.a_ [ P.class_ "wide", P.href_ "#miso-yml" ] [ "miso.yml" ]
    , H.a_ [ P.href_ manual ] [ "Manual" ]
    , H.a_ [ P.href_ repo ] [ "GitHub" ]
    ]
  -- shown by style.css when themeScript has set the theme; theme.js flips it
  , H.button_
    [ P.class_ "theme-toggle", P.type_ "button", P.title_ "Toggle theme"
    , textProp "aria-label" "Toggle theme"
    ]
    [ H.span_ [ P.class_ "icon" ] [] ]
  ]
-----------------------------------------------------------------------------
-- | Before the page is drawn: the theme chosen with the switch, or else the
-- system's, as data-theme on <html> (as on haskell-miso.org).
themeScript :: MisoString
themeScript =
  "(function(){var t=matchMedia('(prefers-color-scheme: dark)').matches?'dark':'light';\
  \try{var s=localStorage.getItem('miso.theme');if(s==='light'||s==='dark')t=s;}catch(e){}\
  \document.documentElement.setAttribute('data-theme',t);})();"
-----------------------------------------------------------------------------
-- | What it is, how to get it, and a terminal that uses it: a recording of
-- miso new, build, dev and watch (demo/, drawn as an animated SVG).
hero :: String -> Html
hero version =
  H.section_ [ P.class_ "hero" ]
  [ H.a_ [ P.class_ "pill", P.href_ (repo <> "/releases/tag/v" <> ms version) ]
    [ H.span_ [ P.class_ "pill-tag" ] [ text (ms ("v" ++ version)) ]
    , "Templates for Supabase and for Lynx"
    ]
  , H.h1_ []
    [ H.span_ [] [ "The miso toolchain," ]
    , H.span_ [ P.class_ "grad" ] [ "in one binary." ]
    ]
  , H.p_ [ P.class_ "lede" ]
    [ "A compiler, a package manager, a dev server and a type checker for \
      \miso apps. MicroHs and MicroCabal are inside the executable, and the \
      \miso library ships next to it already compiled, so there is no GHC, \
      \Cabal or Nix to set up."
    ]
  , H.div_ [ P.class_ "install-box" ]
    [ H.pre_ [ P.class_ "install-line" ]
      [ H.code_ [] [ H.span_ [ P.class_ "prompt", textProp "aria-hidden" "true" ] [ "$ " ], text installCommand ] ]
    -- shown by copy.js, where the clipboard can be written
    , H.button_
      [ P.class_ "copy", P.type_ "button", P.title_ "Copy"
      , textProp "aria-label" "Copy the install command", textProp "data-copy" installCommand
      ]
      [ H.span_ [ P.class_ "icon" ] [] ]
    , H.span_ [ P.class_ "copy-toast", textProp "role" "status" ] [ H.span_ [ P.class_ "icon" ] [], "Copied" ]
    ]
  , H.div_ [ P.class_ "actions" ]
    [ H.a_ [ P.class_ "button primary", P.href_ "#install" ] [ "Install" ]
    , H.a_ [ P.class_ "button", P.href_ manual ] [ "Read the manual" ]
    , H.a_ [ P.class_ "button", P.href_ repo ] [ H.span_ [ P.class_ "github" ] [], "GitHub" ]
    ]
  , H.p_ [ P.class_ "builds" ]
    [ "Builds for"
    , H.span_ [] [ "WebAssembly" ]
    , H.span_ [] [ "JavaScript" ]
    , H.span_ [] [ "native" ]
    , H.span_ [] [ "iOS" ]
    , H.span_ [] [ "Android" ]
    , H.span_ [] [ "HarmonyOS" ]
    ]
  -- one for each theme, shown by style.css
  , H.div_ [ P.class_ "terminal" ]
    [ H.img_ [ P.class_ c, P.src_ ("terminal-" <> c <> ".svg"), P.width_ "668", P.height_ "472", P.alt_ alt ]
    | c <- [ "light", "dark" ]
    ]
  ]
  where
    alt = "A terminal: miso new hello makes a project, miso build compiles it to \
          \WebAssembly, miso dev serves it and rebuilds and reloads the page after \
          \an edit, and miso watch shows a type error with its line, then All good \
          \once it is fixed."
-----------------------------------------------------------------------------
-- | What the tool does, a row each.
inside :: Html
inside =
  H.section_ [ P.class_ "inside" ]
  [ H.h2_ [] [ "Everything a miso app needs" ]
  , H.p_ [ P.class_ "intro" ]
    [ "miso is one executable, with the MicroHs compiler and the MicroCabal \
      \package installer inside. The miso library and its dependencies ship \
      \next to it, already compiled. Add a C compiler, and emscripten for \
      \the browser."
    ]
  , row "Build" [ "miso build" ]
      [ "mhs compiles each program of ", H.code_ [] [ "miso.yml" ]
      , " to C, then the C compiler makes it: cc for a native program, emcc \
        \for the browser. The library is type checked first. On a terminal the \
        \build shows its progress, then what mhs said: warnings, or the error."
      ]
      (sample Shell
        "miso new my-app    # miso.yml, app/Main.hs, static/index.html\n\
        \cd my-app\n\
        \miso build         # public/index.js\n\
        \miso serve         # http://localhost:8000/")
  , row "Live reload" [ "miso dev" ]
      [ "Serves ", H.code_ [] [ "public/" ], " and builds again when the \
        \sources, the static files, C or JavaScript files, ", H.code_ [] [ "miso.yml" ]
      , " or a local dependency change, then reloads the page. A build that \
        \fails shows its log and leaves the last one in the page. A save does \
        \not run emcc: mhs writes the program as combinators, for a runtime \
        \built once with emcc."
      ]
      (terminal
        "$ miso dev\n\
        \==> Serving public/ at http://localhost:8000/ (Ctrl-C to stop)\n\
        \==> Built my-app in 2.0s, reloading the page\n\
        \==> Watching app static cbits jsbits include miso.yml for changes\n\
        \==> Changed: app/Main.hs\n\
        \==> Built my-app in 3.2s, reloading the page")
  , row "Type checking on save" [ "miso watch" ]
      [ "What ghcid does for GHC: on every change, ", H.code_ [] [ "mhs -fno-code" ]
      , " type checks the library, the programs and the tests, without \
        \generating code, in under a second. It shows ", H.code_ [] [ "All good" ]
      , ", or the first error with its file, line and column."
      ]
      (terminal
        "app/Main.hs:28:10: error: type mismatch\n\
        \    expected: JSString\n\
        \    actual:   Int\n\
        \   |\n\
        \28 |   , text n\n\
        \   |          ^\n\
        \\n\
        \warning: type error (0.4s)")
  , row "Packages" [ "miso add", "miso lock", "miso vendor" ]
      [ "Dependencies come from Hackage, at the versions of a Stackage \
        \snapshot (MicroCabal's package list), from git at a tag or commit, or \
        \from a local path. ", H.code_ [] [ "miso.lock" ], " pins every package \
        \a project needs: a version and the sha256 of its tarball, or a commit. \
        \Each package is built once, into a store in ", H.code_ [] [ "~/.miso" ]
      , ", and each project gets its own copies, in ", H.code_ [] [ ".miso/" ], "."
      ]
      (sample Shell
        "miso add split     # to miso.yml, and installed\n\
        \miso lock          # miso.lock: commit it\n\
        \miso update        # the newest Stackage snapshot\n\
        \miso vendor        # the locked sources in vendor/")
  , row "Docs, tests and a REPL" [ "miso docs", "miso test", "miso repl" ]
      [ H.code_ [] [ "miso docs" ], " writes a documentation site for the \
        \library, as Haddock does but with no GHC: search, highlighted source, \
        \and a Hoogle database. ", H.code_ [] [ "miso test" ], " runs the test \
        \programs, ", H.code_ [] [ "miso lint" ], " runs hlint, and "
      , H.code_ [] [ "miso repl" ], " is mhs with the project's modules."
      ]
      (sample Shell
        "miso docs          # docs/: a static site\n\
        \miso test          # build and run the tests\n\
        \miso lint          # hlint, with .hlint.yaml\n\
        \miso repl          # mhs, with the project loaded")
  ]
  where
    row :: MisoString -> [String] -> [Html] -> Html -> Html
    row title names about code =
      H.article_ [ P.class_ "feature" ]
      [ H.div_ []
        [ H.h3_ [] [ text title ]
        , H.p_ [] about
        , H.p_ [ P.class_ "feature-links" ]
          [ H.a_ [ P.href_ (manual <> "#" <> ms (map dash n)) ] [ text (ms n) ] | n <- names ]
        ]
      , code
      ]
    -- the manual's anchor for a command: miso add is #miso-add
    dash c = if c == ' ' then '-' else c
-----------------------------------------------------------------------------
-- | What each target compiles to.
targets :: Html
targets =
  H.section_ [ P.class_ "targets", P.id_ "targets" ]
  [ H.h2_ [] [ "One project, four targets" ]
  , H.p_ [ P.class_ "intro" ]
    [ "A program's ", H.code_ [] [ "target" ], " in ", H.code_ [] [ "miso.yml" ]
    , " says what it compiles to. A project with several programs can build \
      \each one for a different target."
    ]
  , H.div_ [ P.class_ "table" ]
    [ H.table_ []
      [ H.thead_ []
        [ H.tr_ [] [ H.th_ [] [ "Target" ], H.th_ [] [ "What it builds" ], H.th_ [] [ "Where" ], H.th_ [] [ "Needs" ] ] ]
      , H.tbody_ []
        [ target "native" "the default"
            [ "A program for this machine, by way of C: a server, a tool, or a \
              \page rendered to HTML, as this site is" ]
            "dist/NAME" "a C compiler"
        , target "browser" ""
            [ "WebAssembly, for the browser" ]
            "public/" "emscripten"
        , target "browser_js" ""
            [ "JavaScript, for the browser" ]
            "public/" "emscripten"
        , target "lynx" ""
            [ "JavaScript for ", H.a_ [ P.href_ "https://lynxjs.org" ] [ "Lynx" ]
            , ", bundled with its rspeedy, for the iOS, Android and HarmonyOS \
              \apps in ", H.code_ [] [ "ios/" ], ", ", H.code_ [] [ "android/" ]
            , " and ", H.code_ [] [ "harmony/" ]
            ]
            "dist/main.lynx.bundle" "emscripten and Node.js"
        ]
      ]
    ]
  ]
  where
    target :: MisoString -> MisoString -> [Html] -> MisoString -> MisoString -> Html
    target name note what out needs =
      H.tr_ []
      [ H.th_ [ textProp "scope" "row" ]
        ( H.code_ [] [ text name ] : [ H.span_ [ P.class_ "note" ] [ text note ] | note /= "" ] )
      , H.td_ [] what
      , H.td_ [] [ H.code_ [] [ text out ] ]
      , H.td_ [] [ text needs ]
      ]
-----------------------------------------------------------------------------
-- | The project file: an example, and what each field means.
misoYml :: Html
misoYml =
  H.section_ [ P.class_ "yml", P.id_ "miso-yml" ]
  [ H.h2_ [] [ "miso.yml" ]
  , H.p_ [ P.class_ "intro" ]
    [ "A project is a directory with a ", H.code_ [] [ "miso.yml" ]
    , ", in place of a .cabal file. It is a small subset of YAML: mappings, \
      \lists, scalars and comments. A project with one program needs only "
    , H.code_ [] [ "name" ], ", ", H.code_ [] [ "version" ], " and its "
    , H.code_ [] [ "dependencies" ], "; this one has a library, two programs and a test."
    ]
  , H.div_ [ P.class_ "yml-grid" ]
    [ H.figure_ []
      [ H.figcaption_ [] [ H.span_ [ P.class_ "file-name" ] [ "miso.yml" ] ]
      , sample Yaml
          "name: todo\n\
          \version: 0.1.0\n\
          \synopsis: A todo list\n\
          \license: BSD-3-Clause\n\
          \dependencies:            # for every component\n\
          \  - miso\n\
          \  - split                # from Hackage\n\
          \library:                 # modules the programs share\n\
          \  source-dirs: [src]\n\
          \executables:\n\
          \  web:                   # miso dev web\n\
          \    main: Main\n\
          \    source-dirs: [app]\n\
          \    target: browser\n\
          \    dependencies:        # added to the project's\n\
          \      - name: supabase-miso\n\
          \        git: https://github.com/haskell-miso/supabase-miso\n\
          \        rev: v0.3.0.0    # a tag or a commit\n\
          \  cli:                   # miso run cli\n\
          \    main: Cli\n\
          \    source-dirs: [cli]   # native, the default\n\
          \tests:\n\
          \  spec:                  # miso test\n\
          \    main: Spec\n\
          \    source-dirs: [test]"
      ]
    , H.div_ [ P.class_ "fields" ]
      [ group "The package"
          [ ("name, version", [ "Required. The name is a letter, then letters, digits and -; the version is numbers and dots." ])
          , ("synopsis, author, license", [ "One line about the package, who wrote it, and an SPDX license id." ])
          ]
      , group "A program"
          [ ("main", [ "The main module (default Main)." ])
          , ("source-dirs", [ "Where its modules are (default [app])." ])
          , ("target", [ "native (the default), browser, browser_js or lynx." ])
          , ("static-dir", [ "Files copied next to a browser program (default static)." ])
          , ("mhs-options", [ "Flags for the compiler." ])
          ]
      , group "Dependencies"
          [ ("- split", [ "From Hackage, at the version of the Stackage snapshot." ])
          , ("version:", [ "From Hackage, at another version." ])
          , ("git: and rev:", [ "From git, at a tag or a commit, with cabal ", H.code_ [] [ "flags:" ], " if needed." ])
          , ("path:", [ "A local checkout, installed again when its files change." ])
          ]
      , group "Components"
          [ ("library:", [ "Modules the programs and tests share: ", H.code_ [] [ "source-dirs" ], " (default [src]) and ", H.code_ [] [ "exposed-modules" ], "." ])
          , ("executables:", [ "Several programs, each named, each with the fields of a program and its own dependencies." ])
          , ("tests:", [ "Programs that ", H.code_ [] [ "miso test" ], " runs, which pass when they exit with 0." ])
          ]
      , group "C and JavaScript"
          [ ("c-sources, js-sources", [ "C files, and JavaScript for browser programs (globs)." ])
          , ("include-dirs, cpp-options", [ "For the C files and for modules that use CPP." ])
          , ("cc-options, ld-options, extra-libraries", [ "For the C compiler and the linker." ])
          ]
      , H.p_ [ P.class_ "fields-note" ]
        [ H.code_ [] [ "miso lock" ], " writes ", H.code_ [] [ "miso.lock" ]
        , " next to it, and ", H.code_ [] [ "miso vendor" ], " a ", H.code_ [] [ "vendor/" ]
        , ": commit both. "
        , H.a_ [ P.href_ (repo <> "#misoyml") ] [ "Every field, in the README" ]
        ]
      ]
    ]
  ]
  where
    group :: MisoString -> [(MisoString, [Html])] -> Html
    group title fields =
      H.div_ [ P.class_ "field-group" ]
      [ H.h3_ [] [ text title ]
      , H.dl_ [] (concat [ [ H.dt_ [] [ H.code_ [] [ text name ] ], H.dd_ [] about ] | (name, about) <- fields ])
      ]
-----------------------------------------------------------------------------
-- | Every command, as miso help groups them; build.sh checks that none is
-- left out.
commands :: Html
commands =
  H.section_ [ P.class_ "commands", P.id_ "commands" ]
  [ H.h2_ [] [ "Commands" ]
  , H.p_ [ P.class_ "intro" ]
    [ "The commands that work on a project read ", H.code_ [] [ "miso.yml" ]
    , " in the current directory. "
    , H.a_ [ P.href_ manual ] [ "The manual" ]
    , " describes each one in full: its arguments, what it writes, and when it fails."
    ]
  , H.div_ [ P.class_ "command-groups" ]
    [ group "Project"
        [ ("new", "new NAME [--template T]", "Make a project in a new directory, from a template")
        , ("templates", "templates", "List the templates")
        , ("init", "init", "Make the current directory a project; it asks for the name, license and template")
        , ("build", "build [NAME...]", "Install the dependencies, type check the library, and build every program (or those named)")
        , ("run", "run [NAME] [ARGS]", "Build and run a native program")
        , ("test", "test [NAME...] [-- ARGS]", "Build and run the tests")
        , ("dev", "dev [NAME] [--port N]", "Serve a browser program, build it again on a change, and reload the page")
        , ("serve", "serve [--port N]", "Serve public/, as it is")
        , ("watch", "watch [NAME]", "Type check on every change, and show the first error")
        , ("lint", "lint [ARGS]", "Run hlint on the sources")
        , ("repl", "repl", "mhs, interactively, with the project's modules and packages")
        , ("lsp", "lsp [ARGS]", "A language server for an editor: errors, types and completion (MicroHs's mhs-lsp, experimental)")
        , ("docs", "docs [--out DIR] [--no-types]", "A documentation site for the library, in docs/")
        , ("clean", "clean", "Remove what builds make: dist/, public/, .miso/ and the caches")
        ]
    , group "Dependencies"
        [ ("install", "install", "Install the dependencies of miso.yml, in .miso/")
        , ("add", "add PKG...", "Add packages to miso.yml, keeping its comments, and install them")
        , ("remove", "remove PKG...", "Remove packages from miso.yml")
        , ("list", "list", "The packages: the tool's, and the project's")
        , ("lock", "lock", "Write miso.lock, keeping the versions locked already")
        , ("update", "update", "Lock everything again at the newest Stackage snapshot and git commits")
        , ("vendor", "vendor", "Copy the locked sources to vendor/, so builds never download")
        , ("cabal", "cabal", "Print the .cabal file other projects build the library with")
        ]
    , group "The tool"
        [ ("doctor", "doctor", "Check the installation and the tools, and say how to fix what is missing")
        , ("upgrade", "upgrade [VERSION]", "Install the latest release, or VERSION, in place")
        , ("uninstall", "uninstall [--yes]", "Remove miso, its packages and caches; it asks first")
        , ("version", "version", "The versions of miso and of MicroHs")
        , ("help", "help", "The commands")
        , ("mhs", "mhs ARGS", "The MicroHs compiler")
        , ("mcabal", "mcabal ARGS", "MicroCabal, with miso's mhs")
        ]
    ]
  ]
  where
    group :: MisoString -> [(MisoString, MisoString, MisoString)] -> Html
    group title cmds =
      H.div_ [ P.class_ "command-group" ]
      [ H.h3_ [] [ text title ]
      , H.dl_ [] (concat
          [ [ H.dt_ [] [ H.a_ [ P.href_ (manual <> "#miso-" <> name) ] [ H.code_ [] [ text ("miso " <> usage) ] ] ]
            , H.dd_ [] [ text about ]
            ]
          | (name, usage, about) <- cmds ])
      ]
-----------------------------------------------------------------------------
-- | The templates of miso new.
templates :: Html
templates =
  H.section_ [ P.class_ "templates" ]
  [ H.h2_ [] [ "Start from a template" ]
  , H.p_ [ P.class_ "intro" ]
    [ H.code_ [] [ "miso new NAME --template T" ]
    , " makes a project that builds and runs as it is, with a README that says how."
    ]
  , H.ul_ []
    [ template "counter" [ "The smallest miso app, and the default." ]
    , template "router" [ "Pages with URLs: a router, and links between the pages." ]
    , template "canvas" [ "Drawing on a canvas, driven by the model." ]
    , template "lynx"
        [ "A counter for iOS, Android and HarmonyOS with Lynx, with the three \
          \apps that run it." ]
    , template "supabase"
        [ "A todo list kept in Supabase, with "
        , H.a_ [ P.href_ "https://supabase.haskell-miso.org" ] [ "supabase-miso" ]
        , ": sign-ins, row level security and live changes, and a workflow that builds it." ]
    ]
  ]
  where
    template :: MisoString -> [Html] -> Html
    template name about =
      H.li_ []
      [ H.code_ [] [ text name ]
      , H.p_ [] about
      ]
-----------------------------------------------------------------------------
-- | How to install it, what it needs, and where it runs.
install :: Html
install =
  H.section_ [ P.class_ "install", P.id_ "install" ]
  [ H.h2_ [] [ "Install" ]
  , H.div_ [ P.class_ "install-grid" ]
    [ H.div_ []
      [ H.p_ []
        [ "The script downloads the release for your OS and architecture, \
          \checks its sha256, shows what it will put in ", H.code_ [] [ "~/.miso" ]
        , " and asks first. Then ", H.code_ [] [ "miso doctor" ], " checks \
          \the tools."
        ]
      , sample Shell
          "curl -fsSL https://haskell-miso.org/download | sh\n\
          \\n\
          \# or with nix\n\
          \nix profile install github:haskell-miso/cli#miso"
      , H.p_ []
        [ H.code_ [] [ "miso upgrade" ], " installs a new release in place, and "
        , H.code_ [] [ "miso uninstall" ], " removes it."
        ]
      ]
    , H.div_ []
      [ H.h3_ [] [ "Platforms" ]
      , H.ul_ [ P.class_ "plain" ]
        [ H.li_ [] [ "Linux, x86_64 and aarch64 (static)" ]
        , H.li_ [] [ "macOS, Apple Silicon and Intel" ]
        , H.li_ [] [ "Windows, x86_64, in ", H.a_ [ P.href_ "https://www.msys2.org" ] [ "MSYS2" ] ]
        ]
      , H.h3_ [] [ "Requirements" ]
      , H.ul_ [ P.class_ "plain" ]
        [ H.li_ [] [ "A C compiler: mhs compiles to C" ]
        , H.li_ [] [ H.a_ [ P.href_ "https://emscripten.org" ] [ "emscripten" ], ", for browser, browser_js and lynx" ]
        , H.li_ [] [ "Node.js for lynx, and the SDKs of the apps" ]
        , H.li_ [] [ "curl, tar and git; hlint for ", H.code_ [] [ "miso lint" ] ]
        ]
      ]
    ]
  ]
-----------------------------------------------------------------------------
footer :: Html
footer =
  H.footer_ [ P.class_ "footer" ]
  [ H.p_ [] [ "This site is made with miso: a native program, built with the miso CLI." ]
  , H.nav_ []
    [ H.a_ [ P.href_ manual ] [ "Manual" ]
    , H.a_ [ P.href_ repo ] [ "GitHub" ]
    , H.a_ [ P.href_ (repo <> "/releases") ] [ "Releases" ]
    , H.a_ [ P.href_ "https://haskell-miso.org" ] [ "haskell-miso.org" ]
    ]
  ]
-----------------------------------------------------------------------------
-- * Code samples
-----------------------------------------------------------------------------
data Lang = Yaml | Shell
  deriving Eq
-----------------------------------------------------------------------------
-- | A code sample, highlighted.
sample :: Lang -> String -> Html
sample lang code =
  H.pre_ [ P.class_ "code" ]
  [ H.code_ [] [ if cls == "" then text (ms s) else H.span_ [ P.class_ cls ] [ text (ms s) ] | (cls, s) <- tokens lang code ] ]
-----------------------------------------------------------------------------
-- | What a terminal showed: the command after $, miso's ==> and its
-- warnings in colour, and mhs's errors in the colours miso shows them in
-- (colorErrors in Miso.CLI.Progress).
terminal :: String -> Html
terminal out =
  H.pre_ [ P.class_ "code term" ]
  [ H.code_ [] (go False (lines out)) ]
  where
    -- whether the line is after a type mismatch, which colours its types
    go _ [] = []
    go mismatch (l : ls) = let (vs, m) = colour mismatch l in vs ++ [ "\n" ] ++ go m ls
    colour mismatch l
      | Just c <- stripPrefix "$ " l = ([ H.span_ [ P.class_ "tk-prompt" ] [ "$ " ], H.span_ [ P.class_ "tk-cmd" ] [ text (ms c) ] ], False)
      | Just r <- stripPrefix "==> " l = ([ H.span_ [ P.class_ "tk-type" ] [ "==> " ], text (ms r) ], False)
      | Just r <- stripPrefix "warning:" l = ([ H.span_ [ P.class_ "tk-num" ] [ "warning:" ], text (ms r) ], False)
      -- "   |", "28 |   , text n" and "   |          ^"
      | Just (pre, rest) <- split " |" l, not (null pre), all (== ' ') pre || all isDigit pre
      , null rest || take 1 rest == " " =
          let src = drop 1 rest
              (pad, caret) = span (== ' ') src
              gutter = H.span_ [ P.class_ "tk-type" ] [ text (ms (pre ++ " |" ++ take 1 rest)) ]
          in if all (== ' ') pre && caret == "^"
               then ([ gutter, text (ms pad), H.span_ [ P.class_ "tk-err" ] [ "^" ] ], False)
               else ([ gutter, text (ms src) ], False)
      -- app/Main.hs:28:10: error: type mismatch
      | Just (at, what) <- split ": error: " l, not (null at), take 1 at /= " " =
          ( [ H.span_ [ P.class_ "tk-loc" ] [ text (ms at) ], ": ", H.span_ [ P.class_ "tk-err" ] [ "error:" ], text (ms (' ' : what)) ]
          , " mismatch" `isSuffixOf` what )
      | mismatch, Just t <- stripPrefix "    expected: " l = ([ "    expected: ", H.span_ [ P.class_ "tk-str" ] [ text (ms t) ] ], True)
      | mismatch, Just t <- stripPrefix "    actual:   " l = ([ "    actual:   ", H.span_ [ P.class_ "tk-err" ] [ text (ms t) ] ], True)
      | otherwise = ([ text (ms l) ], False)
    split p = go' []
      where
        go' acc r
          | p `isPrefixOf` r = Just (reverse acc, drop (length p) r)
          | otherwise = case r of { [] -> Nothing; c : r' -> go' (c : acc) r' }
-----------------------------------------------------------------------------
-- | A sample's tokens: (class, text), with "" for plain text.
tokens :: Lang -> String -> [(MisoString, String)]
tokens lang = merge . go
  where
    go [] = []
    go s@(c : cs)
      | "# " `isPrefixOf` s || s == "#" = let (a, b) = break (== '\n') s in ("tk-comment", a) : go b
      | isAlpha c || c == '_' =
          let (w, rest) = span ident s in (wordClass w rest, w) : go rest
      | otherwise = ("", [c]) : go cs
    ident x = isAlphaNum x || x == '_' || x == '-'
    wordClass w rest
      | lang == Yaml, ':' : r <- rest, not ("//" `isPrefixOf` r) = "tk-kw"
      | lang == Shell, w `elem` [ "miso", "curl", "nix", "cd", "sh" ] = "tk-cmd"
      | otherwise = ""
    merge ((a, x) : (b, y) : rest) | a == b = merge ((a, x ++ y) : rest)
    merge (t : rest) = t : merge rest
    merge [] = []
-----------------------------------------------------------------------------
