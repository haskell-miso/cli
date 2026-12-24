-- | miso lsp: MicroHs's language server (mhs-lsp), for a miso project.
module Miso.CLI.Lsp (lsp, lspCpphs) where

import Control.Monad (forM)
import Data.List (find, isPrefixOf)
import System.Directory (canonicalizePath, doesDirectoryExist, doesFileExist, getCurrentDirectory, setCurrentDirectory)
import System.Environment (lookupEnv, setEnv, withArgs)
import System.Exit (exitWith)

import qualified LSP.Main as LSP

import Miso.CLI.Config
import Miso.CLI.Util

-- | MicroHs's language server (mhs-lsp), for an editor to run: LSP on
-- stdin and stdout.  It finds packages as miso mhs does (the project's,
-- then the tool's), and modules in the source dirs of miso.yml; mhs-lsp
-- itself reads a .cabal file for those, which a project does not have.
-- Nothing is installed first, as miso repl does: stdout is the editor's.
--
-- The project is the nearest miso.yml, here or in a directory above (the
-- other commands look here only): an editor starts its server where it
-- likes, the root of the repository or the directory of the file.
lsp :: [String] -> IO ()
lsp as = do
  mroot <- above =<< getCurrentDirectory
  setupCpphs
  dirs <- case mroot of
    Nothing -> pure []
    Just root -> do
      setCurrentDirectory root
      -- packagePath goes by MISO_PROJECT first: it is this project
      setEnv "MISO_PROJECT" root
      wrapCpphs
      withConfig (\cfg -> pure [ root ++ "/" ++ d | d <- allSourceDirs cfg ])
  path <- packagePath
  withArgs (path ++ map ("-i" ++) dirs ++ as) LSP.main
  where
    above d = do
      ok <- doesFileExist (d ++ "/" ++ configFile)
      if ok then pure (Just d) else if null d then pure Nothing else above (parent d)

-- | The cpphs that lspCpphs runs.
cpphsVar :: String
cpphsVar = "MISO_LSP_CPPHS"

-- | mhs-lsp has no -D and -I for the modules it runs cpphs on (imported
-- ones with CPP), but the cpphs it runs is $MHSCPPHS, one program with no
-- arguments: make that this tool, which adds them (lspCpphs).
wrapCpphs :: IO ()
wrapCpphs = do
  cpphs <- lookupEnv "MHSCPPHS"
  case cpphs of
    Nothing -> pure ()
    Just c -> do
      setEnv cpphsVar c
      setEnv "MHSCPPHS" =<< self

-- | When miso lsp's compiler runs this tool as its cpphs: what does that,
-- given the arguments for cpphs (--strip OPTIONS FILE -OOUT).
lspCpphs :: IO (Maybe ([String] -> IO ()))
lspCpphs = fmap preprocess <$> lookupEnv cpphsVar
  where
    -- #line 1 "FILE"
    lineFile = takeWhile (/= '"') . drop 1 . dropWhile (/= '"') . takeWhile (/= '\n')
    preprocess cpphs as = do
      root <- getCurrentDirectory
      -- the argument that is not an option is a copy of the module, with
      -- where the module is in its first line
      file <- maybe (pure "") (fmap lineFile . readFile') (find ((/= "-") . take 1) as)
      opts <- withConfig (\cfg -> cppFor cfg root file)
      exitWith =<< runExitCode (unwords (map quote (cpphs : opts ++ as)))

-- | The -D and -I miso build has for a module: those of the component whose
-- source dirs it is in (the nearest; the library before a program).  The
-- editor may name the module through a symbolic link (/tmp on macOS), and
-- the root is without any: compare real paths.  The files miso.yml lists
-- are not looked for, as a build does (libraryArgs, programArgs): a C source
-- that is not made yet is no reason not to check a module.
cppFor :: Config -> FilePath -> FilePath -> IO [String]
cppFor cfg root file = do
  dir <- real (parent file)
  there <- doesDirectoryExist "include"
  owners <- fmap concat $ forM components $ \(dirs, args) -> do
    ds <- mapM (real . ((root ++ "/") ++)) dirs
    pure [ (length d, args there) | d <- ds, d `isPrefixOf` dir ]
  pure $ case [ args | (n, args) <- owners, n == maximum (map fst owners) ] of
    args : _ -> args
    [] -> []
  where
    components =
      [ (libSourceDirs l, options [(True, libNative l)] (cfgMhsOptions cfg ++ libMhsOptions l)) | Just l <- [cfgLibrary cfg] ]
      ++ [ (exeSourceDirs e, options (natives e) (programOptions cfg e)) | e <- cfgExecutables cfg ++ cfgTests cfg ]
    -- include/ is the library's, or with no library, each program's
    natives e = case cfgLibrary cfg of
      Just l -> [(True, libNative l), (False, exeNative e)]
      Nothing -> [(True, exeNative e)]
    options ns mhsOptions there =
      [ "-I" ++ d | (dflt, n) <- ns, d <- maybe [ "include" | dflt, there ] id (includeDirs n) ]
      ++ concatMap (cppOptions . snd) ns ++ defines mhsOptions
    real p = parts <$> canonicalizePath p
    parts p = case break (`elem` "/\\") p of
      (a, _ : b) -> [ a | a `notElem` ["", "."] ] ++ parts b
      (a, []) -> [ a | a `notElem` ["", "."] ]
    -- not the -D and -I that are for the C compiler
    defines (o : _ : as) | o `elem` ["-optc", "-optl"] = defines as
    defines (a : as) = [ a | take 2 a `elem` ["-D", "-I"] ] ++ defines as
    defines [] = []
