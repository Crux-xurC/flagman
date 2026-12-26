{-# LANGUAGE OverloadedStrings #-}

-- | flag-direct undirect: directed L0 JSON, as former stores had it → the L0 JSON it
-- was made from (docs/ptopmap.md#d-views).
module Main (main) where

import qualified Data.ByteString.Lazy.Char8 as BL
import           Flagman.Direct             (undirect)
import           Flagman.L0                 (decodeL0, encodeL0)
import           System.Environment         (getArgs)
import           System.Exit                (exitFailure)
import           System.IO                  (hPutStrLn, stderr)

main :: IO ()
main = do
  args <- getArgs
  raw <- case args of
    "undirect" : file | Just get <- source file -> get
    _ -> do
      hPutStrLn stderr "usage: flag-direct undirect [FILE]   (L0 JSON, else on stdin -> L0 JSON)"
      exitFailure
  case undirect <$> decodeL0 raw of
    Left e   -> hPutStrLn stderr ("flag-direct: " <> e) >> exitFailure
    Right l0 -> BL.putStrLn (encodeL0 l0)
  where
    source []  = Just BL.getContents
    source [f] = Just (BL.readFile f)
    source _   = Nothing
