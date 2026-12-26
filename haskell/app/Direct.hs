{-# LANGUAGE OverloadedStrings #-}

-- | flag-direct: L0 JSON on stdin → directed L0 JSON on stdout (reifies edges
-- into relation nodes, inserts merge nodes; docs/ptopmap.md#d-pipeline step 2),
-- or, with @undirect@, back.
module Main (main) where

import qualified Data.ByteString.Lazy.Char8 as BL
import           Flagman.Direct             (direct, undirect)
import           Flagman.L0                 (decodeL0, encodeL0)
import           System.Environment         (getArgs)
import           System.Exit                (exitFailure)
import           System.IO                  (hPutStrLn, stderr)

main :: IO ()
main = do
  args <- getArgs
  (step, raw) <- case args of
    "direct" : file | Just get <- source file   -> (,) direct <$> get
    "undirect" : file | Just get <- source file -> (,) (Right . undirect) <$> get
    _ -> do
      hPutStrLn stderr "usage: flag-direct direct|undirect [FILE]   (L0 JSON, else on stdin -> L0 JSON)"
      exitFailure
  case decodeL0 raw >>= step of
    Left e   -> hPutStrLn stderr ("flag-direct: " <> e) >> exitFailure
    Right l0 -> BL.putStrLn (encodeL0 l0)
  where
    source []  = Just BL.getContents
    source [f] = Just (BL.readFile f)
    source _   = Nothing
