-- | What mhs is given to check the library and to build a program: the
-- source dirs and options of miso.yml, and the C, JavaScript and include
-- files that go with them.
module Miso.CLI.Build
  ( buildProgram
  , checkLibrary
  , libraryArgs
  , programArgs
  , nativeFiles
  , libraryFiles
  , modulesIn
  , emccTargets
  , emsdk
  , checkEmcc
  , needNode
  , nodejs
  ) where

import Control.Concurrent (threadDelay)
import Control.Monad (filterM, forM, forM_, unless, when)
import Data.Char (toLower)
import Data.List (intercalate, isPrefixOf, isSuffixOf, sort)
import System.Directory (createDirectoryIfMissing, doesDirectoryExist, doesFileExist, listDirectory)
import qualified System.Info as Info

import Miso.CLI.Color
import Miso.CLI.Config
import Miso.CLI.Lock (sha256File)
import Miso.CLI.Progress
import Miso.CLI.Util
import MicroHs.Compile (mhsVersion)

-- | The C files, JavaScript files and include dirs of a program (the
-- library's, then its own), with the globs expanded.  The cbits/*.c,
-- jsbits/*.js and include/ defaults are the library's, or with no library,
-- each program's.
nativeFiles :: Config -> Executable -> IO ([FilePath], [FilePath], [FilePath])
nativeFiles cfg exe = do
  let lib = fmap libNative (cfgLibrary cfg)
      own = exeNative exe
      dflt = maybe True (const False) lib     -- the program has the defaults
  (lc, lj, li) <- maybe (pure ([], [], [])) (nativeFilesOf True) lib
  (oc, oj, oi) <- nativeFilesOf dflt own
  pure (lc ++ oc, lj ++ oj, li ++ oi)

-- | The C, JavaScript and include files of the library (with the defaults
-- cbits/*.c, jsbits/*.js and include/, where they are there).
libraryFiles :: Library -> IO ([FilePath], [FilePath], [FilePath])
libraryFiles lib = nativeFilesOf True (libNative lib)

-- | The C and JavaScript files and include dirs of one component; with dflt,
-- the defaults apply to what miso.yml does not list.
nativeFilesOf :: Bool -> Native -> IO ([FilePath], [FilePath], [FilePath])
nativeFilesOf dflt n = files
  where
    files = do
      c <- globs (pick dflt ["cbits/*.c"] (cSources n))
      j <- globs (pick dflt ["jsbits/*.js"] (jsSources n))
      i <- existing (pick dflt ["include"] (includeDirs n))
      pure (c, j, i)
    -- a default applies where its directory is there; what miso.yml lists must be
    pick dflt d = maybe (if dflt then Left d else Right []) Right
    globs (Left ps) = concat <$> mapM (expand False) ps
    globs (Right ps) = concat <$> mapM (expand True) ps
    existing (Left ds) = filterM' doesDirectoryExist ds
    existing (Right ds) = do
      forM ds $ \d -> do
        ok <- doesDirectoryExist d
        unless ok $ failWith ("miso.yml: include dir " ++ d ++ " does not exist")
        pure d

-- | The files a glob matches: a path, or one with * and ? in its last part
-- (cbits/*.c).  Must it match something?
expand :: Bool -> String -> IO [FilePath]
expand must p
  | any (`elem` "*?") p = do
      let (dir, pat) = splitLast p
      isDir <- doesDirectoryExist (if null dir then "." else dir)
      es <- if isDir then listDirectory (if null dir then "." else dir) else pure []
      let ms = [ (if null dir then "" else dir ++ "/") ++ e | e <- sort es, take 1 e /= ".", matches pat e ]
      when (must && null ms) $ failWith ("miso.yml: no files match " ++ p)
      pure ms
  | otherwise = do
      ok <- doesFileExist p
      when (must && not ok) $ failWith ("miso.yml: " ++ p ++ " does not exist")
      pure [ p | ok ]
  where
    splitLast s = let (f, d) = break (== '/') (reverse s) in (reverse (drop 1 d), reverse f)

matches :: String -> String -> Bool
matches ('*' : ps) s = matches ps s || (not (null s) && matches ('*' : ps) (tail s))
matches ('?' : ps) (_ : s) = matches ps s
matches (p : ps) (c : s) = p == c && matches ps s
matches [] [] = True
matches _ _ = False

filterM' :: (a -> IO Bool) -> [a] -> IO [a]
filterM' p = fmap concat . mapM (\x -> (\b -> [ x | b ]) <$> p x)

-- | The modules under a source dir: A/B.hs is A.B.
modulesIn :: FilePath -> IO [String]
modulesIn dir = go dir []
  where
    go d prefix = do
      isDir <- doesDirectoryExist d
      if not isDir then pure [] else do
        es <- listDirectory d
        fmap concat $ forM [ e | e <- es, take 1 e /= "." ] $ \e -> do
          sub <- doesDirectoryExist (d ++ "/" ++ e)
          if sub
            then go (d ++ "/" ++ e) (prefix ++ [e])
            else pure [ intercalate "." (prefix ++ [take (length e - 3) e]) | ".hs" `isSuffixOf'` e ]

-- | mhs's arguments to type check the library (the exposed modules, or all
-- of them), and how many modules that is.
libraryArgs :: Config -> Library -> IO ([String], Int)
libraryArgs cfg lib = do
  mods <- maybe (concat <$> mapM modulesIn (libSourceDirs lib)) pure (libExposed lib)
  when (null mods) $ failWith ("the library has no modules in " ++ unwords (libSourceDirs lib))
  let n = libNative lib
  incs <- maybe (filterM' doesDirectoryExist ["include"]) pure (includeDirs n)
  pure ( ["-fno-code"] ++ [ "-i" ++ d | d <- libSourceDirs lib ]
         ++ [ "-I" ++ d | d <- incs ] ++ cppOptions n
         ++ cfgMhsOptions cfg ++ libMhsOptions lib ++ mods
       , length mods )

-- | Type check the library.
checkLibrary :: Config -> Library -> IO ()
checkLibrary cfg lib = do
  (args, n) <- libraryArgs cfg lib
  info ("Checking " ++ cfgName cfg ++ " " ++ cfgVersion cfg ++ " (library)")
  (ok, out) <- captureSelf ("mhs " ++ unwords (map quote args))
  putStr (unlines (filter (/= "No code generated") (lines out)))
  unless ok $ failWith "the library does not type check"
  success ("Checked " ++ show n ++ " module" ++ (if n == 1 then "" else "s"))

-- | mhs's arguments to build a program, to the output file, or with
-- Nothing, to type check it.  A dev build compiles the C without
-- optimization (emcc takes about a third of the time of -Oz, for a bigger
-- file, which does not matter on localhost), and is verbose: miso dev shows
-- what mhs is doing while it builds.
programArgs :: Bool -> Config -> Executable -> Maybe FilePath -> IO [String]
programArgs devBuild cfg exe out = do
  (cs, js, incs) <- nativeFiles cfg exe
  let natives = maybe [] (\l -> [libNative l]) (cfgLibrary cfg) ++ [exeNative exe]
      isNat = isNative exe
      -- browser_rts: the runtime of miso dev's builds (devComb)
      browser = maybe False (`elem` ["browser", "browser_rts"]) (exeTarget exe)
      check = maybe True (const False) out
      -- the native linker is GNU ld on Linux (macOS's ld64 needs no help)
      gnuLd = map toLower Info.os == "linux"
  pure $ [ "-i" ++ d | d <- programDirs cfg exe ]
      ++ [ "-I" ++ d | d <- incs ] ++ concatMap cppOptions natives
      ++ (if isNat || check then [] else maybe [] (\t -> ["-t" ++ t]) (exeTarget exe))
      ++ programOptions cfg exe
      ++ (if check then ["-fno-code"] else
            cs
            -- mhs embeds the .js files it is given (emcc --pre-js)
            ++ [ j | not isNat, j <- js ]
            ++ concat [ ["-optc", o] | n <- natives, o <- ccOptions n ]
            ++ concat [ ["-optl", o] | n <- natives, o <- ldOptions n ]
            -- mhs puts these before the program's C file, and GNU ld (with
            -- --as-needed, the default on Ubuntu and Debian) drops a library
            -- that nothing before it needs: so on Linux, link them anyway
            ++ [ o | isNat, gnuLd, any (not . null . extraLibraries) natives, o <- ["-optl", "-Wl,--no-as-needed"] ]
            ++ concat [ ["-optl", "-l" ++ l] | n <- natives, l <- extraLibraries n ]
            -- the instructions for exceptions (and longjmp) that browsers
            -- keep; emcc still makes the old, deprecated try by default
            ++ (if browser then ["-optc", "-sWASM_LEGACY_EXCEPTIONS=0"] else [])
            ++ (if devBuild && not isNat then ["-optc", "-O0"] else [])
            ++ (if devBuild then ["-v"] else [])
            ++ maybe [] (\o -> ["-o" ++ o]) out)
      ++ [exeMain exe]

-- | The mhs targets that compile with emcc (see mhs.conf).
emccTargets :: [String]
emccTargets = ["browser", "browser_js", "browser_rts", "emscripten", "emscripten_js", "emscripten_web", "lynx"]

emsdk :: String
emsdk = "https://emscripten.org/docs/getting_started/downloads.html"

-- | Stop before building programs whose target compiles with emcc, when
-- emcc is not installed: mhs would get as far as running it, and fail with
-- its whole command line.  The commands check first, before installing
-- the dependencies.  A dev build of a browser or Lynx program needs emcc
-- only for a runtime it has not built before (devRuntime): with one built
-- already it goes ahead, and devRuntime stops if it needs another.
checkEmcc :: Bool -> [Executable] -> IO ()
checkEmcc devBuild exes = do
  loader <- rtsLoader
  cached <- builtRuntimes
  forM_ exes $ \exe -> do
    let comb = (exeTarget exe == Just "browser" && loader /= Nothing) || isLynx exe
    unless (devBuild && comb && cached) (needEmcc exe)
    when (isLynx exe) (needNode exe)

-- | Whether $MISO_HOME/rts has a runtime that devRuntime built for this mhs.
builtRuntimes :: IO Bool
builtRuntimes = do
  dir <- (++ "/rts") <$> misoHome
  there <- doesDirectoryExist dir
  if not there then pure False else
    any (\f -> ("rts-" ++ mhsVersion ++ "-") `isPrefixOf` f && ".js" `isSuffixOf` f) <$> listDirectory dir

-- | Stop when the program's target compiles with emcc and emcc is not installed.
needEmcc :: Executable -> IO ()
needEmcc exe = case exeTarget exe of
  Just t | t `elem` emccTargets -> do
    ok <- have "emcc"
    unless ok $ failWith (exeName exe ++ " has target: " ++ t ++ ", which needs emcc (emscripten), and it is not installed: "
                          ++ emsdk ++ " (miso doctor checks the tools)")
  _ -> pure ()

nodejs :: String
nodejs = "https://nodejs.org"

-- | Stop when a Lynx program's bundler cannot run: Lynx's rspeedy, which
-- runs on Node.js (and npm installs it).
needNode :: Executable -> IO ()
needNode exe = do
  ok <- and <$> mapM have ["node", "npm"]
  unless ok $ failWith (exeName exe ++ " has target: lynx, whose bundler (Lynx's rspeedy) needs Node.js (node and npm), and it is not installed: "
                        ++ nodejs ++ " (miso doctor checks the tools)")

-- | Build a program, and return the output file.  A browser program is
-- public/index.js, next to a copy of its static dir, or with several
-- browser programs, public/NAME/index.js.  A Lynx program is
-- dist/main.lynx.bundle (buildLynx).
buildProgram :: Bool -> Config -> Executable -> IO FilePath
buildProgram devBuild cfg exe | isLynx exe = buildLynx devBuild cfg exe
buildProgram devBuild cfg exe = do
  let nat = isNative exe
      web = webDir cfg exe
      outFile = if nat then "dist/" ++ exeName exe else web ++ "/index.js"
  args <- programArgs devBuild cfg exe (Just outFile)
  createDirectoryIfMissing True (if nat then "dist" else web)
  static <- doesDirectoryExist (exeStaticDir exe)
  when (exeStaticDir exe /= "static" && not static) $
    failWith ("miso.yml: static-dir " ++ exeStaticDir exe ++ " does not exist")
  when (static && not nat) $ run ("cp -R " ++ quote (exeStaticDir exe) ++ "/. " ++ quote web ++ "/")
  let what = "Building " ++ cfgName cfg ++ " " ++ cfgVersion cfg ++ (if exeName exe == cfgName cfg then "" else " (" ++ exeName exe ++ ")")
  loader <- rtsLoader
  took <- case loader of
    Just js | devBuild && exeTarget exe == Just "browser" -> info what >> devComb cfg exe web js >> pure Nothing
    _ -> do
      took <- runMhs what args
      -- a dev build's program, which this index.js does not read
      unless nat $ run ("rm -f " ++ quote (web ++ "/app.comb"))
      pure took
  success ("Built " ++ outFile ++ maybe "" (" in " ++) took)
  pure outFile

-- | Build a Lynx program: mhs makes its JavaScript, .miso/lynx/index.js,
-- which Lynx's bundler, rspeedy, makes into dist/main.lynx.bundle (with
-- package.json and lynx.config.mjs, from miso new --template lynx); the
-- first build installs rspeedy (npm install).  The bundle, and its sha256,
-- are copied into the project's apps: ios/, android/, harmony/.  A dev build
-- stops at the JavaScript, which it makes without a C compiler (lynxComb):
-- miso dev's rspeedy dev bundles it, and serves it.
buildLynx :: Bool -> Config -> Executable -> IO FilePath
buildLynx devBuild cfg exe = do
  hasConfig <- and <$> mapM doesFileExist ["package.json", "lynx.config.mjs"]
  unless hasConfig $
    failWith (exeName exe ++ " has target: lynx, whose bundler needs package.json and lynx.config.mjs (miso new --template lynx makes them)")
  let js = ".miso/lynx/index.js"
      bundle = "dist/main.lynx.bundle"
      what = "Building " ++ cfgName cfg ++ " " ++ cfgVersion cfg ++ (if exeName exe == cfgName cfg then "" else " (" ++ exeName exe ++ ")")
  createDirectoryIfMissing True ".miso/lynx"
  took <- if devBuild then info what >> lynxComb cfg exe >> pure Nothing
          else programArgs False cfg exe (Just js) >>= runMhs what
  modules <- doesDirectoryExist "node_modules"
  unless modules $ do
    step "installing Lynx's bundler (npm install, once)"
    run "npm install --no-audit --no-fund"
  if devBuild then success ("Built " ++ js) >> pure js else do
    step "bundling it with rspeedy"
    run "npx --no-install rspeedy build"
    h <- sha256File bundle
    writeFile (bundle ++ ".sha256") (h ++ "  main.lynx.bundle\n")
    -- where each app loads it from (and the sha256 the Android app checks)
    let apps = [ ("android", "android/app/src/main/assets", True)
               , ("ios", "ios/Resource", False)
               , ("harmony", "harmony/entry/src/main/resources/rawfile", True) ]
    copied <- fmap concat $ forM apps $ \(app, dir, sha) -> do
      there <- doesDirectoryExist app
      if not there then pure [] else do
        createDirectoryIfMissing True dir
        run ("cp " ++ unwords (map quote (bundle : [ bundle ++ ".sha256" | sha ])) ++ " " ++ quote dir ++ "/")
        pure [app ++ "/"]
    success ("Built " ++ bundle ++ maybe "" (\t -> " (mhs: " ++ t ++ ")") took
             ++ (if null copied then "" else ", copied into " ++ intercalate ", " copied))
    pure bundle

-- | Run mhs.  On a terminal its output goes to the build log, and the
-- build is shown as it runs (Miso.CLI.Progress), then what mhs said
-- (warnings, errors); how long it took.  Otherwise mhs prints as it goes (miso dev
-- shows the log of miso build --dev this way).
runMhs :: String -> [String] -> IO (Maybe String)
runMhs what args = do
  tty <- isTerminal
  if not tty
    then do
      info what
      runSelf ("mhs " ++ unwords (map quote args))
      pure Nothing
    else do
      me <- self
      (r, took) <- logged (threadDelay 100000) what buildLog
                     (quote me ++ " mhs " ++ unwords (map quote ("-v" : filter (/= "-v") args)))
      -- its warnings, or why it failed
      showLog buildLog
      when (r /= 0) $ failWith ("the build failed (" ++ took ++ ")")
      pure (Just took)

-- | The loader of the browser runtime (target browser_rts), if the
-- installed MicroHs has it.
rtsLoader :: IO (Maybe FilePath)
rtsLoader = do
  db <- toolDb
  -- the data directory is packages/MicroHs-VERSION (packages/mhs-VERSION before 0.16.9)
  let candidates = [ db ++ "/packages/" ++ d ++ "-" ++ mhsVersion ++ "/data/src/runtime/web/rts-web.js" | d <- ["MicroHs", "mhs"] ]
  found <- filterM doesFileExist candidates
  pure (case found of { js : _ -> Just js; [] -> Nothing })

-- | A dev build without a C compiler: mhs writes the program as combinators
-- (app.comb), which a runtime built once runs (index.js).
devComb :: Config -> Executable -> FilePath -> FilePath -> IO ()
devComb cfg exe web loader = do
  let comb = web ++ "/app.comb"
  writeComb cfg exe comb
  rts <- devRuntime cfg exe "browser_rts" comb loader []
  run ("cp " ++ quote rts ++ " " ++ quote (web ++ "/index.js"))

-- | Write the program as combinators, and after them its foreign imports
-- (the #####FFI lines).
writeComb :: Config -> Executable -> FilePath -> IO ()
writeComb cfg exe comb = do
  -- the program's sources and options (its type checking arguments)
  checkArgs <- programArgs True cfg exe Nothing
  let srcArgs = filter (/= "-fno-code") (init checkArgs)
  runSelf ("mhs " ++ unwords (map quote (srcArgs ++ ["-o" ++ comb ++ "ffi", exeMain exe])))
  run ("mv -f " ++ quote (comb ++ "ffi") ++ " " ++ quote comb)

-- | The runtime that runs the combinators of writeComb: the program's
-- target is the one given, and the loader is the JavaScript that gets them
-- to it.  It is built with emcc and kept in $MISO_HOME/rts for the next
-- builds with the same key (which has the keyed files too).
--
-- mhs writes a runtime with a table of the foreign imports of the program
-- it compiles, and only of those the program uses.  So the runtime is built
-- from an empty program, with the imports of every package there is
-- (--embed-ffis): a save that uses another function of miso has its import
-- already.
-- A program with foreign imports, or C or JavaScript files, of its own gets
-- a runtime built from itself instead, for the imports it uses then (mhs
-- would compile the C files of a package it both uses and embeds twice).
devRuntime :: Config -> Executable -> String -> FilePath -> FilePath -> [FilePath] -> IO FilePath
devRuntime cfg exe target comb loader keyed = do
  (cs, js, incs) <- nativeFiles cfg exe
  dirs <- filterM doesDirectoryExist (programDirs cfg exe)
  imports <- if null dirs then pure False
             else tryRun ("grep -rqsE '^[[:space:]]*foreign[[:space:]]+(import|export)' " ++ unwords (map quote dirs))
  home <- misoHome
  let dir = home ++ "/rts"
      keyFile = dir ++ "/key.tmp"
      -- (the output is a placeholder until the key, which names it, is known)
      out = "-o" ++ "RUNTIME"
      own = imports || not (null (cs ++ js))
  createDirectoryIfMissing True (dir ++ "/empty")
  (rtsArgs, inputs, what) <-
    if own then do
      -- the program's foreign imports, its arguments (C and JavaScript
      -- files, their options), and those files
      args <- (++ [loader]) <$> programArgs False cfg exe { exeTarget = Just target } (Just "RUNTIME")
      headers <- concat <$> mapM (\d -> listDirectory d >>= filterM doesFileExist . map ((d ++ "/") ++) . sort) incs
      -- (LC_ALL=C: the combinators are bytes, not text in the locale's
      -- encoding; the foreign imports are the lines from #####FFI to
      -- #####Names, which starts the names of the program's definitions)
      pure (args, "LC_ALL=C sed -n '/^#####FFI$/,/^#####Names$/p' " ++ quote comb ++ concatMap (\f -> "; cat " ++ quote f) (cs ++ js ++ headers),
            "for this program's foreign imports and C and JavaScript files")
    else do
      writeFile (dir ++ "/empty/Main.hs") "module Main(main) where\n\nmain :: IO ()\nmain = pure ()\n"
      pkgs <- packageFiles
      let exceptions = if target == "browser_rts" then ["-optc", "-sWASM_LEGACY_EXCEPTIONS=0"] else []
          -- a package may import a C function that emscripten's headers do
          -- not declare (base: waitpid); it is there to link with
          args = ["-i" ++ dir ++ "/empty", "-t" ++ target] ++ concat [ ["--embed-ffis", f] | f <- pkgs ] ++ exceptions
                 ++ ["-optc", "-Wno-error=implicit-function-declaration", out, "Main", loader]
      pure (args, concatMap (\f -> "cat " ++ quote f ++ "; ") pkgs ++ "true", "for these packages")
  run ("{ " ++ inputs ++ "; printf '%s\\n' " ++ unwords (map quote (filter (/= out) rtsArgs))
       ++ concatMap (\f -> "; cat " ++ quote f) keyed ++ "; } | cksum > " ++ quote keyFile)
  key <- map (\c -> if c == ' ' then '-' else c) . takeWhile (/= '\n') <$> readFile' keyFile
  let rts = dir ++ "/rts-" ++ mhsVersion ++ "-" ++ key ++ ".js"
  have <- doesFileExist rts
  unless have $ do
    needEmcc exe
    step ("building the runtime with emcc (once, " ++ what ++ ")")
    runSelf ("mhs " ++ unwords (map quote [ if a == out then "-o" ++ rts ++ ".tmp" else a | a <- rtsArgs ]))
    run ("mv -f " ++ quote (rts ++ ".tmp") ++ " " ++ quote rts)
  pure rts

-- | The package files mhs finds for this project (see packagePath): of a
-- package in two databases, the first one, as mhs loads it.
packageFiles :: IO [FilePath]
packageFiles = do
  dbs <- packagePath
  found <- forM [ d ++ "/packages" | '-' : 'a' : d <- dbs, not (null d) ] $ \d -> do
    there <- doesDirectoryExist d
    fs <- if there then sort . filter (".pkg" `isSuffixOf`) <$> listDirectory d else pure []
    pure [ (name f, d ++ "/" ++ f) | f <- fs ]
  pure (firsts [] (concat found))
  where
    -- NAME-1.2.3.pkg: the name is what is before the version
    name = reverse . drop 1 . dropWhile (`elem` "0123456789.") . drop 4 . reverse
    firsts _ [] = []
    firsts seen ((n, f) : rest) | n `elem` seen = firsts seen rest
                                | otherwise = f : firsts (n : seen) rest

-- | A dev build of a Lynx program without a C compiler, as devComb: the
-- JavaScript that rspeedy dev bundles, .miso/lynx/index.js, imports the
-- combinators (comb.js, the only file a build changes) and then the runtime
-- (rts.js, replaced only by another runtime: rspeedy has a 2 MB file to
-- read again then).
--
-- rspeedy dev makes every module that names WebSocket import Lynx's own
-- (its reloading client needs it), which fails on the main thread, where
-- there is no lynx.getJSModule: the app showed nothing.  miso's JavaScript
-- names WebSocket, so rts.js has a WebSocket of its own, the global one, as
-- in a bundle of miso build.  Each file is put in place whole (mv), for
-- rspeedy dev not to bundle half of one.
lynxComb :: Config -> Executable -> IO ()
lynxComb cfg exe = do
  let dir = ".miso/lynx"
      comb = dir ++ "/app.comb"
      loader = dir ++ "/loader.js"
      from = dir ++ "/rts.from"
      index = dir ++ "/index.js"
      imports = "import './comb.js';\nimport './rts.js';\n"
      place f = " > " ++ quote (f ++ ".tmp") ++ " && mv -f " ++ quote (f ++ ".tmp") ++ " " ++ quote f
  writeComb cfg exe comb
  writeFile loader lynxLoader
  rts <- devRuntime cfg exe "lynx" comb loader [loader]
  placed <- doesFileExist from
  old <- if placed then readFile' from else pure ""
  when (old /= rts) $ do
    run ("{ echo 'var WebSocket = globalThis.WebSocket;'; cat " ++ quote rts ++ "; }" ++ place (dir ++ "/rts.js"))
    writeFile from rts
  -- (base64 on Linux breaks its lines)
  run ("{ printf 'globalThis.misoComb = \"'; base64 < " ++ quote comb ++ " | tr -d '\\n'; printf '\";\\n'; }" ++ place (dir ++ "/comb.js"))
  there <- doesFileExist index
  now <- if there then readFile' index else pure ""
  when (now /= imports) $ writeFile index imports

-- | The loader of the Lynx dev runtime (an emcc --pre-js, as miso's own
-- JavaScript is): miso's JavaScript starts Haskell with emscripten's
-- callMain, once Lynx has called renderPage.  Here callMain runs the
-- combinators in globalThis.misoComb (base64: comb.js) instead of the
-- program compiled into the runtime, as MicroHs's rts-web.js does for a
-- browser.
lynxLoader :: String
lynxLoader = unlines
  [ "callMain = function () {"
  , "  var s = globalThis.misoComb, n = s.length, t = new Uint8Array(128), i, j = 0;"
  , "  var abc = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';"
  , "  for (i = 0; i < 64; i++) t[abc.charCodeAt(i)] = i;"
  , "  while (n > 0 && s.charCodeAt(n - 1) === 61) n--;"
  , "  var len = (n * 3) >> 2, p = _mhs_js_alloc(len);"
  , "  for (i = 0; i < n; i += 4) {"
  , "    var a = t[s.charCodeAt(i)], b = t[s.charCodeAt(i + 1)], c = t[s.charCodeAt(i + 2)], d = t[s.charCodeAt(i + 3)];"
  , "    HEAPU8[p + j++] = (a << 2) | (b >> 4);"
  , "    if (j < len) HEAPU8[p + j++] = ((b & 15) << 4) | (c >> 2);"
  , "    if (j < len) HEAPU8[p + j++] = ((c & 3) << 6) | d;"
  , "  }"
  , "  try {"
  , "    _mhs_run_web(p, len);"
  , "  } catch (e) {"
  , "    // The program exiting is not an error (emscripten unwinds with it)."
  , "    if (e !== 'unwind' && !(e && e.name === 'ExitStatus')) throw e;"
  , "  } finally {"
  , "    // The runtime has parsed the program by now, and keeps no pointer into it."
  , "    if (!(Module.mhsjs && Module.mhsjs.dead)) _mhs_js_free_mem(p);"
  , "  }"
  , "};"
  ]
