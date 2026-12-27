-- | miso serve, miso dev (serve, rebuild on changes, and reload the page,
-- or a Lynx program's app), and miso watch (type check on changes).
module Miso.CLI.Serve (serve, dev, watch) where

import Control.Concurrent (threadDelay)
import Control.Monad (forM, unless, when)
import System.IO (hFlush, stdout)
import Data.List (isPrefixOf)
import Foreign.C.String (CString, withCAString)
import Foreign.C.Types (CInt (..), CLong (..))
import System.Directory (createDirectoryIfMissing, doesDirectoryExist, doesFileExist, listDirectory, removeFile)

import Miso.CLI.Build
import Miso.CLI.Color
import Miso.CLI.Config
import Miso.CLI.Deps (installDeps)
import Miso.CLI.Progress
import Miso.CLI.QR (qrCode)
import Miso.CLI.Util

-- cbits/serve.c
foreign import ccall "serve.h miso_serve_start" c_start :: CString -> CInt -> CInt -> IO CInt
foreign import ccall "serve.h miso_serve_poll" c_poll :: CInt -> IO ()
foreign import ccall "serve.h miso_serve_reload" c_reload :: IO ()
foreign import ccall "serve.h miso_mtime" c_mtime :: CString -> IO CLong
foreign import ccall "serve.h miso_now_ms" c_nowMs :: IO CLong
foreign import ccall "serve.h miso_quit_on_ctrl_c" c_quitOnCtrlC :: IO ()
foreign import ccall "serve.h miso_spawn_server" c_spawnServer :: CString -> IO CLong
foreign import ccall "serve.h miso_child_done" c_childDone :: CLong -> IO CInt

-- | Serve dir on the port, or, when none was asked for, on the first free
-- one from 8000; the URL shown is of the page at path in it.
start :: FilePath -> String -> Maybe Int -> Bool -> IO ()
start dir path mport devMode = do
  c_quitOnCtrlC
  let try p = withCAString dir $ \d -> c_start d (fromIntegral p) (if devMode then 1 else 0)
      firstFree [] = failWith "no free port in 8000-8099; pick one with --port"
      firstFree (p : ps) = do
        r <- try p
        if r == 0 then pure p else firstFree ps
  port <- case mport of
    Just p -> do
      r <- try p
      when (r /= 0) $ failWith ("cannot serve on port " ++ show p ++ " (in use?); leave out --port to take a free one")
      pure p
    Nothing -> firstFree [8000 .. 8099]
  when (mport == Nothing && port /= 8000) $ step ("port 8000 is in use, so " ++ show port)
  url <- colored 1 [Bold, Cyan] ("http://localhost:" ++ show port ++ "/" ++ path)
  success ("Serving " ++ dir ++ "/ at " ++ url ++ " (Ctrl-C to stop)")

-- | Serve public/.
serve :: Maybe Int -> IO ()
serve port = do
  ok <- doesDirectoryExist "public"
  unless ok $ failWith "no public/ here: miso build first (target: browser)"
  start "public" "" port False
  let loop = c_poll 1000 >> loop
  loop

-- | Build a browser program (the one named, or the first), serve public/,
-- and on a change of the sources rebuild and reload the page.  A Lynx
-- program is served by Lynx's own dev server instead (devLynx).
dev :: Maybe Int -> Maybe String -> Config -> IO ()
dev mport mname cfg = do
  exe <- case mname of
    Just n -> either failWith pure (findProgram cfg n)
    -- (a browser program, or else a Lynx one)
    Nothing -> case filter (\e -> not (isNative e || isLynx e)) (cfgExecutables cfg) ++ filter isLynx (cfgExecutables cfg) of
      e : _ -> pure e
      [] | null (cfgExecutables cfg) -> failWith (noProgram cfg "nothing to serve")
         | otherwise -> failWith "miso dev is for browser and Lynx targets (target: browser or lynx in miso.yml)"
  when (isNative exe) $
    failWith (exeName exe ++ " is a native program; miso dev is for browser and Lynx targets (target: browser or lynx in miso.yml)")
  -- before serving: without emcc no build of it can work (unless a dev
  -- build's runtime was built already)
  checkEmcc True [exe]
  if isLynx exe then devLynx mport cfg exe else do
    -- Serve first (the URL shows at once, and the port is checked before a
    -- long build), then build: the page reloads when the build is done.
    let web = webDir cfg exe
    createDirectoryIfMissing True web
    start "public" (drop (length "public/") (web ++ "/")) mport True
    _ <- devBuild (c_poll 100) (", reloading the page", " (the page keeps the last build)") cfg exe
    info ("Watching " ++ unwords (watched cfg exe) ++ " for changes")
    snap <- snapshot cfg exe
    loop exe snap
  where
    loop exe old = do
      c_poll 300
      new <- snapshot cfg exe
      if new == old
        then loop exe old
        else do
          info ("Changed: " ++ unwords (take 3 (changed old new)))
          _ <- devBuild (c_poll 100) (", reloading the page", " (the page keeps the last build)") cfg exe
          -- what the build changed (public/ is not watched) does not count
          snapshot cfg exe >>= loop exe

-- | miso dev for a Lynx program: mhs builds its JavaScript
-- (.miso/lynx/index.js: the program as combinators, and a runtime built
-- once, so a build runs no C compiler), on a change of the sources too, and
-- Lynx's dev server, rspeedy dev, bundles that file whenever it changes, serves the
-- bundle to the network (for a phone's Lynx Explorer), and tells the apps
-- that loaded it to load it again, which Lynx Explorer does when its Lynx
-- DevTool is on.  The server starts after the first build that works, as it
-- needs the file.
devLynx :: Maybe Int -> Config -> Executable -> IO ()
devLynx mport cfg exe = do
  when (mport /= Nothing) $
    failWith (exeName exe ++ " is a Lynx program, served by rspeedy dev: its port is server.port in lynx.config.mjs, not --port")
  c_quitOnCtrlC
  info ("Watching " ++ unwords (watched cfg exe) ++ " for changes")
  build Nothing
  where
    build server = do
      -- before the build: a save while it runs is built after it
      snap <- snapshot cfg exe
      ok <- devBuild (threadDelay 100000) (lynxSays server) cfg exe
      server' <- case server of
        Nothing | ok -> Just <$> rspeedyDev
        _ -> pure server
      wait server' snap
    -- there is an app to reload, and to keep, once rspeedy dev serves one
    lynxSays Nothing = ("", "")
    lynxSays (Just _) = (": rspeedy dev bundles it, and reloads the app", " (the app keeps the last build)")
    wait server old = do
      threadDelay 300000
      stopped <- maybe (pure False) (fmap (>= 0) . c_childDone) server
      when stopped $ showLog rspeedyLog >> failWith "rspeedy dev stopped"
      new <- snapshot cfg exe
      if new == old
        then wait server old
        else do
          info ("Changed: " ++ unwords (take 3 (changed old new)))
          build server

-- | What rspeedy dev prints.
rspeedyLog :: FilePath
rspeedyLog = ".miso/lynx/rspeedy.log"

-- | rspeedy dev's configuration: the project's, without source maps.  They
-- are of the runtime and the combinators, not of the Haskell, and rspeedy
-- takes as long again to make them on every save.
rspeedyConfig :: FilePath
rspeedyConfig = ".miso/lynx/dev.config.mjs"

-- | Start rspeedy dev, and show the URL of the bundle when it has said it:
-- on a terminal as a QR code too, which Lynx Explorer scans (black on white,
-- or without colors, as a dark terminal shows it).
rspeedyDev :: IO CLong
rspeedyDev = do
  writeFile rspeedyLog ""
  -- rspeedy dev writes its bundle over miso build's, whose sha256 this is
  let sha = "dist/main.lynx.bundle.sha256"
  stale <- doesFileExist sha
  when stale $ removeFile sha
  writeFile rspeedyConfig $ unlines
    [ "import config from '../../lynx.config.mjs';"
    , "export default { ...config, output: { ...config.output, sourceMap: false } };"
    ]
  pid <- withCAString ("npx --no-install rspeedy dev --config " ++ quote rspeedyConfig ++ " > " ++ quote rspeedyLog ++ " 2>&1 < /dev/null") c_spawnServer
  let url :: Int -> IO String
      url n = do
        threadDelay 200000
        out <- readFile' rspeedyLog
        case bundleUrl out of
          Just u -> pure u
          Nothing -> do
            r <- c_childDone pid
            when (r >= 0 || n > 300) $ putStr out >> failWith "rspeedy dev did not start"
            url (n + 1)
  u <- url 0
  shown <- colored 1 [Bold, Cyan] u
  tty <- isTerminal
  colors <- useColor 1
  scan <- case qrCode (not colors) u of
    Just code | tty -> do
      mapM (colored 1 [Black, OnWhite]) code >>= putStr . unlines
      pure "scan the code with Lynx Explorer, or enter the URL in it"
    _ -> pure "enter the URL in Lynx Explorer"
  success ("Serving the bundle at " ++ shown ++ ": " ++ scan ++ " (Ctrl-C to stop)")
  step "Lynx Explorer reloads the app on a save with Lynx DevTool on (Settings, DevTool Switches; off at first)"
  pure pid

-- | The URL of the bundle in what rspeedy dev has printed: from http to
-- .lynx.bundle, without what is around it (colors, a query).
bundleUrl :: String -> Maybe String
bundleUrl s
  | null s = Nothing
  | "http" `isPrefixOf` s, Just u <- upTo "" (takeWhile (> ' ') s) = Just u
  | otherwise = bundleUrl (drop 1 s)
  where
    end = ".lynx.bundle"
    upTo acc r
      | end `isPrefixOf` r = Just (reverse acc ++ end)
      | otherwise = case r of { [] -> Nothing; c : r' -> upTo (c : acc) r' }

-- | Build in the background (tick waits about 100 ms: the browser's server
-- serves meanwhile), showing the build as it runs (Miso.CLI.Progress).  The
-- log is shown when the build fails.  Reload the pages when it works (a
-- Lynx app is reloaded by rspeedy dev, when it has bundled the build).
-- The two strings end the message of a build that worked, and of one
-- that failed.  Did it work?
devBuild :: IO () -> (String, String) -> Config -> Executable -> IO Bool
devBuild tick (reloads, keeps) cfg exe = do
  me <- self
  (r, took) <- logged tick ("Building " ++ exeName exe) buildLog
                 (quote me ++ " build --dev " ++ quote (exeName exe))
  if r == 0
    then do
      c_reload
      success ("Built " ++ exeName exe ++ " in " ++ took ++ reloads)
    else do
      showLog buildLog
      warn ("the build failed (" ++ took ++ "); fix it and save, and miso dev builds again" ++ keeps)
  pure (r == 0)

-- | What dev watches: the program's sources (and the library's), its
-- static dir, its C, JavaScript and include dirs, miso.yml, and local
-- dependencies.
watched :: Config -> Executable -> [FilePath]
watched cfg exe = watchedFor cfg [exe]

-- | What changes the programs (and the library), of those that are there.
watchedFor :: Config -> [Executable] -> [FilePath]
watchedFor cfg exes = nub' $
  maybe [] libSourceDirs (cfgLibrary cfg) ++ concatMap exeSourceDirs exes
  ++ map exeStaticDir exes
  ++ ["cbits", "jsbits", "include"] ++ concatMap nativeDirs natives
  ++ [configFile] ++ [ p | Just p <- map depPath (allDeps cfg) ]
  where
    natives = maybe [] (\l -> [libNative l]) (cfgLibrary cfg) ++ map exeNative exes
    nativeDirs n = map dirOf (maybe [] id (cSources n) ++ maybe [] id (jsSources n)) ++ maybe [] id (includeDirs n)
    dirOf p = case reverse (dropWhile (/= '/') (reverse p)) of
                "" -> "."
                d -> init d
    nub' = foldr (\x xs -> if x `elem` xs then xs else x : filter (/= x) xs) []

-----------------------------------------------------------------------------
-- miso watch

-- | Type check the library, the programs and the tests (or the one named) whenever
-- they change, and show the first error, as ghcid does: mhs -fno-code
-- takes under a second, where a build takes many (emcc).
watch :: Maybe String -> Config -> IO ()
watch mname cfg = do
  exes <- case mname of
    Just n -> (: []) <$> either failWith pure (either (const (findTest cfg n)) Right (findProgram cfg n))
    Nothing -> pure (cfgExecutables cfg ++ cfgTests cfg)
  installDeps cfg
  tty <- isTerminal
  let paths = filter (/= ".") (watchedFor cfg exes)
      snap = concat <$> mapM files paths
  there <- filterM' (\p -> (||) <$> doesDirectoryExist p <*> doesFileExist p) paths
  let
      check = do
        when tty $ putStr "\ESC[2J\ESC[H" >> hFlush stdout
        t0 <- c_nowMs
        r <- typeCheck cfg exes
        t1 <- c_nowMs
        let took = show ((fromIntegral (t1 - t0) :: Int) `div` 100 `div` 10) ++ "." ++ show ((fromIntegral (t1 - t0) :: Int) `div` 100 `mod` 10) ++ "s"
        case r of
          Right what -> success ("All good: " ++ what ++ " (" ++ took ++ ")")
          Left err -> do
            putStr err
            warn ("type error (" ++ took ++ ")")
        foot <- colored 1 [Dim] ("Watching " ++ unwords there ++ " (Ctrl-C to stop)")
        putStrLn foot
        hFlush stdout
      loop old = do
        threadDelay 300000
        new <- snap
        if new == old then loop old else check >> snap >>= loop
  check
  snap >>= loop

-- | Type check the library, then each program; what was checked, or the
-- first error.
typeCheck :: Config -> [Executable] -> IO (Either String String)
typeCheck cfg exes = do
  lib <- case cfgLibrary cfg of
    Nothing -> pure (Right [])
    Just l -> do
      (args, n) <- libraryArgs cfg l
      r <- mhs args
      pure (fmap (const ["the library (" ++ show n ++ " module" ++ (if n == 1 then "" else "s") ++ ")"]) r)
  case lib of
    Left e -> pure (Left e)
    Right done -> go done exes
  where
    go done [] = pure (Right (intercalate' done))
    go done (e : es) = do
      args <- programArgs False cfg e Nothing
      r <- mhs args
      case r of
        Left err -> pure (Left err)
        Right () -> go (done ++ [exeName e]) es
    mhs args = do
      (ok, out) <- captureSelf ("mhs " ++ unwords (map quote args))
      if ok then pure (Right ()) else Left <$> errorText out
    intercalate' [] = "nothing to check"
    intercalate' xs = foldr1 (\a b -> a ++ ", " ++ b) xs

filterM' :: (a -> IO Bool) -> [a] -> IO [a]
filterM' p = fmap concat . mapM (\x -> (\b -> [ x | b ]) <$> p x)

-- | mhs's error, as an editor reads it: "app/Main.hs": line 3, col 9: ...
-- becomes app/Main.hs:3:9: ..., without the uncaught exception around it;
-- in mhs's colors (colorErrors).
errorText :: String -> IO String
errorText out = unlines <$> (colorErrors =<< mapM line (dropWhile (all (== ' ')) (filter (/= "No code generated") (lines out))))
  where
    marker = "uncaught exception: error: "
    line l =
      case breakOn marker l of
        Just rest -> location rest
        Nothing -> pure l
    location r =
      case r of
        '"' : r1 | (file, '"' : ':' : ' ' : r2) <- break (== '"') r1
                 , Just (ln, r3) <- num "line " r2
                 , Just (col, r4) <- num ", col " r3
                 , ':' : msg <- r4 -> do
            loc <- colored 1 [Bold] (file ++ ":" ++ ln ++ ":" ++ col ++ ":")
            pure (loc ++ msg)
        _ -> pure r
    num p x = if p `isPrefixOf` x then let (d, rest) = span (`elem` "0123456789") (drop (length p) x) in if null d then Nothing else Just (d, rest) else Nothing
    breakOn p x
      | p `isPrefixOf` x = Just (drop (length p) x)
      | otherwise = case x of { [] -> Nothing; _ : xs -> breakOn p xs }

type Snapshot = [(FilePath, Integer)]

snapshot :: Config -> Executable -> IO Snapshot
snapshot cfg exe = concat <$> mapM files (watched cfg exe)

files :: FilePath -> IO Snapshot
files p = do
  isDir <- doesDirectoryExist p
  if isDir
    then do
      es <- listDirectory p
      concat <$> forM [ e | e <- es, not ("." `isPrefixOf` e), e `notElem` ["dist-mcabal", "dist", "public"] ] (\e -> files (p ++ "/" ++ e))
    else do
      isFile <- doesFileExist p
      if isFile
        then do
          t <- withCAString p c_mtime
          pure [(p, fromIntegral t)]
        else pure []

changed :: Snapshot -> Snapshot -> [FilePath]
changed old new =
  [ p | (p, t) <- new, lookup p old /= Just t ] ++ [ p | (p, _) <- old, lookup p new == Nothing ]
