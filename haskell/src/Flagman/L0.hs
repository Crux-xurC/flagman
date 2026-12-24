{-# LANGUAGE OverloadedStrings #-}

-- | L0: a PtoPmap as written — nodes and arcs, no coordinates (docs/ptopmap.md).
module Flagman.L0
  ( Node (..)
  , L0 (..)
  , encodeL0
  , decodeL0
  ) where

import           Data.Aeson           (FromJSON (..), ToJSON (..), eitherDecode,
                                       encode, object, withObject, (.!=), (.:),
                                       (.:?), (.=))
import           Data.Aeson.Types     (Parser)
import qualified Data.ByteString.Lazy as BL
import           Data.Maybe           (catMaybes)
import           Data.Text            (Text)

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

-- | A whole map: its name, its nodes, and its arcs (directed @[from, to]@).
data L0 = L0
  { l0Map   :: Text
  , l0Nodes :: [Node]
  , l0Arcs  :: [(Text, Text)]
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
      , "arcs" .= map (\(a, b) -> [a, b]) (l0Arcs l)
      ]

instance FromJSON L0 where
  parseJSON = withObject "L0" $ \o -> do
    m <- o .: "map"
    ns <- o .: "nodes"
    rawArcs <- o .: "arcs" :: Parser [[Text]]
    arcs <- mapM toPair rawArcs
    pure (L0 m ns arcs)
    where
      toPair [a, b] = pure (a, b)
      toPair xs     = fail ("arc must be [from, to], got " <> show xs)

encodeL0 :: L0 -> BL.ByteString
encodeL0 = encode

decodeL0 :: BL.ByteString -> Either String L0
decodeL0 = eitherDecode
