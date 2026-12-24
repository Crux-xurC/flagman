{-# LANGUAGE OverloadedStrings #-}

-- | L0: a PtoPmap as written — nodes and arcs, no coordinates (docs/ptopmap.md).
module Flagman.L0
  ( Node (..)
  , L0 (..)
  , encodeL0
  ) where

import           Data.Aeson           (ToJSON (..), encode, object, (.=))
import qualified Data.ByteString.Lazy as BL
import           Data.Maybe           (catMaybes)
import           Data.Text            (Text)

-- | One node. The primordial glyph is a circle, the id and a colour
-- (docs/ptopmap.md#d-uniform-node); @label@ and @within@ are optional,
-- @derived@ marks a node a transform made (false at import).
data Node = Node
  { nodeId     :: Text
  , nodeLabel  :: Maybe Text
  , nodeColor  :: Text
  , nodeWithin :: Maybe Text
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
        ]

instance ToJSON L0 where
  toJSON l =
    object
      [ "map" .= l0Map l
      , "nodes" .= l0Nodes l
      , "arcs" .= map (\(a, b) -> [a, b]) (l0Arcs l)
      ]

encodeL0 :: L0 -> BL.ByteString
encodeL0 = encode
