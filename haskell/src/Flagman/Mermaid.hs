-- | Import a mermaid flowchart, in three stages (docs/ptopmap.md#d-import):
--
--   1. "Flagman.Mermaid.Objects" takes the objects out of the source;
--   2. "Flagman.Mermaid.Arrows" finds the arrows between them, by several
--      methods composed;
--   3. 'sorted' puts both in the source's order.
--
-- Nothing is dropped in silence: a line that is not understood is a problem with
-- its number, and then there is no result. Only looks (@classDef@, @style@ …) are
-- passed over.
module Flagman.Mermaid
  ( readMermaid
  , fromMermaid
  ) where

import           Data.List               (sort)
import           Data.Maybe              (isNothing, listToMaybe)
import qualified Data.Set                as S
import           Data.Text               (Text)
import qualified Data.Text               as T
import           Flagman.L0              (L0)
import           Flagman.List
import           Flagman.Mermaid.Arrows  (arrows)
import           Flagman.Mermaid.Objects (Row (..), Skeleton, Token (..), objects)

-- | The diagram, with notes on what may be a mistake in it; or every line that
-- was not understood. The name is the @%% map: NAME@ line's, else the given one.
readMermaid :: Text -> Text -> Either [Problem] ([Problem], Diagram)
readMermaid name0 src = do
  body <- statements source
  let (bad1, objs, skeleton) = objects body
      (bad2, notes, arrs)    = arrows skeleton
  case sort (bad1 ++ bad2) of
    []  -> Right (sort (notes ++ loose objs skeleton), sorted (Diagram name objs arrs))
    bad -> Left bad
  where
    source = zip [1 ..] (map T.strip (T.lines src))
    name   = maybe name0 T.strip (listToMaybe [n | (_, l) <- source, Just n <- [T.stripPrefix "%% map:" l]])

-- | The lines that say something, after the header.
statements :: [(Int, Text)] -> Either [Problem] [(Int, Text)]
statements ls = case filter (not . quiet . snd) (frontMatter ls) of
  (n, l) : rest
    | header l  -> Right [(k, T.stripEnd (T.dropWhileEnd (== ';') s)) | (k, s) <- rest, not (look s)]
    | otherwise -> Left [Problem n ("not a flowchart: " <> T.take 40 l)]
  [] -> Left [Problem 1 "nothing here"]
  where
    quiet l  = T.null l || "%%" `T.isPrefixOf` l
    header l = case T.words (T.dropWhileEnd (== ';') l) of
      [k]    -> k `elem` kinds
      [k, d] -> k `elem` kinds && d `elem` ["TB", "TD", "BT", "LR", "RL"]
      _      -> False
    kinds  = ["flowchart", "graph"]
    look l = T.takeWhile (/= ' ') l `elem` ["classDef", "class", "style", "linkStyle", "click", "direction"]
               && T.any (== ' ') l
    frontMatter ((_, "---") : rest) = drop 1 (dropWhile ((/= "---") . snd) rest)
    frontMatter rest                = rest

-- | Ids with no label that stand only in arrows: right in mermaid, but it is
-- also what a mistyped id looks like.
loose :: [Object] -> Skeleton -> [Problem]
loose objs sk =
  [ Problem (fst (objPos o)) (objId o <> " is only named in an arrow")
  | o <- objs, objKind o == Point, isNothing (objShape o), objId o `S.notMember` alone ]
  where
    alone = S.fromList [i | (_, Tokens [Ref _ i]) <- sk]

fromMermaid :: Text -> Either String L0
fromMermaid src = case readMermaid "map" src of
  Left bad     -> Left (T.unpack (T.intercalate "\n" [ "line " <> T.pack (show n) <> ": " <> t | Problem n t <- bad ]))
  Right (_, d) -> Right (toL0 d)
