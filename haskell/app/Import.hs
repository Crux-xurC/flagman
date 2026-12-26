-- | flag-import: a mermaid flowchart → the object list, or L0 JSON, on stdout.
-- A line that is not understood ends it (every such line is named on stderr);
-- what may be a mistake is noted there too, and does not.
module Main (main) where

import qualified Data.ByteString            as BS
import qualified Data.ByteString.Lazy.Char8 as BL
import           Data.Text                  (Text)
import qualified Data.Text                  as T
import qualified Data.Text.Encoding         as T
import           Flagman.L0                 (encodeL0)
import           Flagman.List               (Diagram, Problem (..), encodeList, toL0)
import           Flagman.Mermaid            (readMermaid)
import           System.Environment         (getArgs)
import           System.Exit                (exitFailure)
import           System.FilePath            (takeBaseName)
import           System.IO                  (stderr)

main :: IO ()
main = do
  args <- getArgs
  case args of
    "list" : file   | Just f <- one file -> run f encodeList
    "import" : file | Just f <- one file -> run f ((<> "\n") . encodeL0 . toL0)
    _ -> do
      say [ "usage: flag-import list [FILE]     mermaid (else on stdin) -> the object list, JSON lines"
          , "       flag-import import [FILE]   mermaid (else on stdin) -> L0 JSON" ]
      exitFailure
  where
    one []  = Just Nothing
    one [f] = Just (Just f)
    one _   = Nothing

run :: Maybe FilePath -> (Diagram -> BL.ByteString) -> IO ()
run file encode = do
  -- bytes, not the locale's text: started from a menu, that may be plain ASCII
  bytes <- maybe BS.getContents BS.readFile file
  let name = maybe "map" (T.pack . takeBaseName) file
  case T.decodeUtf8' bytes of
    Left _    -> say ["flag-import: not UTF-8 text"] >> exitFailure
    Right src -> case readMermaid name (T.dropWhile (== '\xfeff') src) of
      Left bad         -> say (map (problem "") bad) >> exitFailure
      Right (notes, d) -> say (map (problem "note: ") notes) >> BL.putStr (encode d)
  where
    problem kind (Problem n t) = "flag-import: line " <> T.pack (show n) <> ": " <> kind <> t

say :: [Text] -> IO ()
say = BS.hPut stderr . T.encodeUtf8 . T.unlines
