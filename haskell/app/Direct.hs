{-# LANGUAGE OverloadedStrings #-}

-- | flag-direct: L0 JSON on stdin → directed L0 JSON on stdout (reifies edges
-- into relation nodes, inserts merge nodes; docs/ptopmap.md#d-pipeline step 2).
module Main (main) where

import qualified Data.ByteString.Lazy.Char8 as BL
import           Flagman.Direct             (direct)
import           Flagman.L0                 (decodeL0, encodeL0)
import           System.Environment         (getArgs)
import           System.Exit                (exitFailure)
import           System.IO                  (hPutStrLn, stderr)

main :: IO ()
main = do
  args <- getArgs
  raw <- case args of
    ["direct"]    -> BL.getContents
    ["direct", f] -> BL.readFile f
    _             -> do
      hPutStrLn stderr "usage: flag-direct direct [FILE]   (L0 JSON on stdin -> directed L0 JSON)"
      exitFailure
  case decodeL0 raw >>= direct of
    Left e   -> hPutStrLn stderr ("flag-direct: " <> e) >> exitFailure
    Right l0 -> BL.putStrLn (encodeL0 l0)
