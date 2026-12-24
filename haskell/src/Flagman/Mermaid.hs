{-# LANGUAGE OverloadedStrings #-}

-- | Import the mermaid flowchart subset into L0 (docs/ptopmap.md#d-pipeline, step 1).
--
-- Supported, line by line:
--
--   * a header @flowchart <dir>@ / @graph <dir>@ is skipped;
--   * @%% map: NAME@ sets the map's name (default @map@); other @%%@ are comments;
--   * @subgraph ID@ … @end@ nests: a node is made for @ID@, and the nodes inside
--     it take @within: ID@ (a @subgraph@ is containment, docs#d-containment-morphism);
--   * a node declaration @A[Label]@ / @A(Label)@ / @A{Label}@ / @A@;
--   * an edge @A --> B@ or @A --- B@, chained (@A --> B --> C@), with an optional
--     @-->|label|@ (the label is dropped at L0; @direct@ reifies edges later).
--
-- Edges stay as arcs here; @direct@ turns them into relation nodes. Every node is
-- given the colour @grey@ for now (colour by kind comes later, docs/issues.md).
module Flagman.Mermaid
  ( fromMermaid
  ) where

import           Control.Monad (foldM)
import           Data.Char     (isAlpha, isAlphaNum)
import           Data.Maybe    (fromMaybe, listToMaybe)
import           Data.Text     (Text)
import qualified Data.Text     as T
import           Flagman.L0    (L0 (..), Node (..))

data St = St
  { stOrder :: [Text]            -- node ids, first-seen last (reversed)
  , stNodes :: [(Text, Node)]
  , stArcs  :: [(Text, Text)]    -- reversed
  , stStack :: [Text]            -- open subgraphs, innermost first
  }

emptySt :: St
emptySt = St [] [] [] []

fromMermaid :: Text -> Either String L0
fromMermaid src = do
  let allLines = map T.strip (T.lines src)
      mapName =
        fromMaybe "map" $
          listToMaybe [T.strip nm | l <- allLines, Just nm <- [T.stripPrefix "%% map:" l]]
      body =
        [ s
        | raw <- allLines
        , let s = T.strip (fst (T.breakOn "%%" raw))
        , not (T.null s)
        , not (isHeader s)
        ]
  st <- foldM line emptySt body
  let nodeFor i = fromMaybe (Node i Nothing "grey" Nothing False) (lookup i (stNodes st))
      nodes = [nodeFor i | i <- reverse (stOrder st)]
  pure (L0 mapName nodes (reverse (stArcs st)))

isHeader :: Text -> Bool
isHeader s = any (`T.isPrefixOf` s) ["flowchart ", "graph "] || s `elem` ["flowchart", "graph"]

line :: St -> Text -> Either String St
line st s
  | firstWord == "subgraph" = do
      let gid = fst (parseRef (T.strip (T.drop (T.length "subgraph") s)))
      st' <-
        if T.null gid
          then Left "subgraph needs an id"
          else addNode st gid Nothing
      pure st' {stStack = gid : stStack st'}
  | s == "end" = pure st {stStack = drop 1 (stStack st)}
  | otherwise =
      case splitEdge s of
        Just refs0 ->
          let refs = filter (not . T.null) refs0
          in if length refs >= 2
               then do
                 (st2, ids) <- foldM collect (st, []) refs
                 let order = reverse ids
                     arcs = zip order (drop 1 order)
                 pure st2 {stArcs = reverse arcs ++ stArcs st2}
               else Left ("incomplete edge: " <> T.unpack s)
        Nothing -> fst <$> addRef st s
  where
    firstWord = T.takeWhile (/= ' ') s
    collect (s0, acc) r = do
      (s1, i) <- addRef s0 r
      pure (s1, i : acc)

-- | Parse a node reference, register it, and give back its id.
addRef :: St -> Text -> Either String (St, Text)
addRef st t = do
  let (i, lbl) = parseRef t
  st' <- addNode st i lbl
  pure (st', i)

addNode :: St -> Text -> Maybe Text -> Either String St
addNode st i lbl
  | not (validId i) = Left ("bad id: " <> T.unpack i)
  | otherwise =
      case lookup i (stNodes st) of
        Just n ->
          let n' =
                n
                  { nodeLabel = keep (nodeLabel n) lbl
                  , nodeWithin = keep (nodeWithin n) (listToMaybe (stStack st))
                  }
          in pure st {stNodes = replaceAt i n' (stNodes st)}
        Nothing ->
          let n = Node i lbl "grey" (listToMaybe (stStack st)) False
          in pure st {stNodes = (i, n) : stNodes st, stOrder = i : stOrder st}
  where
    keep (Just x) _ = Just x
    keep Nothing y  = y

replaceAt :: Text -> Node -> [(Text, Node)] -> [(Text, Node)]
replaceAt i n = map (\(k, v) -> if k == i then (k, n) else (k, v))

validId :: Text -> Bool
validId i = case T.uncons i of
  Just (c, _) -> isAlpha c && T.all (\x -> isAlphaNum x || x == '_' || x == '-') i
  Nothing     -> False

-- | @A[Label]@ → @("A", Just "Label")@; @A@ → @("A", Nothing)@.
parseRef :: Text -> (Text, Maybe Text)
parseRef t0 =
  let t = T.strip t0
      i = T.takeWhile isIdChar t
      rest = T.strip (T.drop (T.length i) t)
      inner = T.dropAround (`elem` ("[]{}()\"' " :: String)) rest
  in (i, if T.null inner then Nothing else Just inner)

isIdChar :: Char -> Bool
isIdChar c = isAlphaNum c || c == '_' || c == '-'

-- | Split an edge line at @-->@ / @---@ into its node references, dropping an
-- optional @|label|@ after @-->@. 'Nothing' when the line holds no link.
splitEdge :: Text -> Maybe [Text]
splitEdge l
  | hasLink l = Just (map T.strip (go l ""))
  | otherwise = Nothing
  where
    hasLink t = "-->" `T.isInfixOf` t || "---" `T.isInfixOf` t
    go t cur
      | T.null t = [cur]
      | "-->" `T.isPrefixOf` t = cur : go (dropLabel (T.drop 3 t)) ""
      | "---" `T.isPrefixOf` t = cur : go (T.drop 3 t) ""
      | otherwise = go (T.tail t) (T.snoc cur (T.head t))
    dropLabel t =
      let t' = T.stripStart t
      in case T.uncons t' of
           Just ('|', r) -> T.drop 1 (T.dropWhile (/= '|') r)
           _             -> t
