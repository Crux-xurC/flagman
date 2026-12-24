{-# LANGUAGE OverloadedStrings #-}

-- | flag-import: mermaid (flowchart subset) on stdin → L0 JSON on stdout.
module Main (main) where

import qualified Data.ByteString.Lazy.Char8 as BL
import qualified Data.Text.IO               as TIO
import           Flagman.L0                 (encodeL0)
import           Flagman.Mermaid            (fromMermaid)
import           System.Environment         (getArgs)
import           System.Exit                (exitFailure)
import           System.IO                  (hPutStrLn, stderr)

main :: IO ()
main = do
  args <- getArgs
  src <- case args of
    ["import"]    -> TIO.getContents
    ["import", f] -> TIO.readFile f
    _             -> do
      hPutStrLn stderr "usage: flag-import import [FILE]   (mermaid on stdin -> L0 JSON)"
      exitFailure
  case fromMermaid src of
    Left e   -> hPutStrLn stderr ("flag-import: " <> e) >> exitFailure
    Right l0 -> BL.putStrLn (encodeL0 l0)
