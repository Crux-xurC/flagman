{-# LANGUAGE OverloadedStrings #-}

-- | L0: a PtoPmap as written — nodes and arcs, no coordinates (docs/ptopmap.md).
module Flagman.L0
  ( Node (..)
  , Arc (..)
  , freshId
  , L0 (..)
  , encodeL0
  , decodeL0
  ) where

import           Control.Applicative  ((<|>))
import           Data.Aeson           (FromJSON (..), ToJSON (..), eitherDecode,
                                       encode, object, withObject, (.!=), (.:),
                                       (.:?), (.=))
import           Data.Aeson.Types     (Parser)
import qualified Data.ByteString.Lazy as BL
import           Data.List            (mapAccumL)
import           Data.Maybe           (catMaybes)
import qualified Data.Set             as S
import           Data.Text            (Text)
import qualified Data.Text            as T

-- | One node. The primordial glyph is a circle, the id and a colour
-- (docs/ptopmap.md#d-uniform-node); @label@ and @within@ are optional,
-- @derived@ marks a node a transform made (false at import, docs#d-provenance).
data Node = Node
  { nodeId      :: Text
  , nodeLabel   :: Maybe Text
  , nodeColor   :: Text
  , nodeWithin  :: Maybe Text
  , nodeDerived :: Bool
  }
  deriving (Eq, Show)

-- | An arrow @from → to@, itself an object with an id: @direct@ makes it the node
-- of that id (docs/ptopmap.md#d-identity).
data Arc = Arc
  { arcId   :: Text
  , arcFrom :: Text
  , arcTo   :: Text
  }
  deriving (Eq, Ord, Show)

-- | A whole map: its name, its nodes, and its arcs.
data L0 = L0
  { l0Map   :: Text
  , l0Nodes :: [Node]
  , l0Arcs  :: [Arc]
  }
  deriving (Eq, Show)

instance ToJSON Node where
  toJSON n =
    object $
      catMaybes
        [ Just ("id" .= nodeId n)
        , (\l -> "label" .= l) <$> nodeLabel n
        , Just ("color" .= nodeColor n)
        , (\w -> "within" .= w) <$> nodeWithin n
        , if nodeDerived n then Just ("derived" .= True) else Nothing
        ]

instance FromJSON Node where
  parseJSON = withObject "Node" $ \o ->
    Node
      <$> o .: "id"
      <*> o .:? "label"
      <*> o .:? "color" .!= "grey"
      <*> o .:? "within"
      <*> o .:? "derived" .!= False

instance ToJSON L0 where
  toJSON l =
    object
      [ "map" .= l0Map l
      , "nodes" .= l0Nodes l
      , "arcs" .= [object ["id" .= i, "from" .= a, "to" .= b] | Arc i a b <- l0Arcs l]
      ]

instance FromJSON L0 where
  parseJSON = withObject "L0" $ \o -> do
    m <- o .: "map"
    ns <- o .: "nodes"
    raw <- mapM arc =<< o .: "arcs"
    -- a map written by hand may leave the names out
    let ids = S.fromList (map nodeId ns ++ [i | (Just i, _, _) <- raw])
        name used (Just i, a, b)  = (used, Arc i a b)
        name used (Nothing, a, b) = let i = freshId (a <> "_" <> b) used in (S.insert i used, Arc i a b)
    pure (L0 m ns (snd (mapAccumL name ids raw)))
    where
      arc v = named v <|> pair v
      named = withObject "arc" (\a -> (,,) <$> a .:? "id" <*> a .: "from" <*> a .: "to")
      pair v = parseJSON v >>= \xs -> case xs of
        [a, b] -> pure (Nothing, a, b) :: Parser (Maybe Text, Text, Text)
        _      -> fail ("arc must be [from, to], got " <> show xs)

-- | @base@ if free, else @base_2@, @base_3@, … — a deterministic fresh id.
freshId :: Text -> S.Set Text -> Text
freshId base used = go (2 :: Int) base
  where
    go k i | i `S.member` used = go (k + 1) (base <> "_" <> T.pack (show k))
           | otherwise         = i

encodeL0 :: L0 -> BL.ByteString
encodeL0 = encode

decodeL0 :: BL.ByteString -> Either String L0
decodeL0 = eitherDecode
