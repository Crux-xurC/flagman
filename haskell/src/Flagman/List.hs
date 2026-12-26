-- | The object list: what a diagram file holds, one object or arrow a line
-- (docs/ptopmap.md#d-import). Every source format is brought to this, and
-- flagman opens this.
module Flagman.List
  ( Pos
  , Problem (..)
  , Object (..)
  , Kind (..)
  , Arrow (..)
  , Meaning (..)
  , Diagram (..)
  , sorted
  , encodeList
  , toL0
  ) where

import           Data.Aeson           (Encoding, Series, pairs, (.=))
import           Data.Aeson.Encoding  (encodingToLazyByteString)
import qualified Data.ByteString.Lazy as BL
import           Data.List            (sortOn)
import qualified Data.Map.Strict      as M
import           Data.Text            (Text)
import           Flagman.L0           (L0 (..), Node (..))

-- | Line and column in the source, from 1.
type Pos = (Int, Int)

data Problem = Problem { problemLine :: Int, problemText :: Text }
  deriving (Eq, Ord, Show)

data Kind = Point | Box
  deriving (Eq, Show)

-- | A node, or a box that holds others.
data Object = Object
  { objId    :: Text
  , objKind  :: Kind
  , objLabel :: Maybe Text
  , objNote  :: Maybe Text  -- ^ the small print under a label
  , objShape :: Maybe Text
  , objPos   :: Pos         -- ^ where it is first named
  }
  deriving (Eq, Show)

-- | What an arrow says: its two ends are related, or the first contains the
-- second (docs/ptopmap.md#d-containment-morphism).
data Meaning = Relates | Contains
  deriving (Eq, Show)

data Arrow = Arrow
  { arrFrom    :: Text
  , arrTo      :: Text
  , arrMeaning :: Meaning
  , arrLabel   :: Maybe Text
  , arrDash    :: Bool
  , arrThick   :: Bool
  , arrHead    :: Bool
  , arrBoth    :: Bool      -- ^ a head at the start too
  , arrPos     :: Pos
  }
  deriving (Eq, Show)

data Diagram = Diagram
  { diaName    :: Text
  , diaObjects :: [Object]
  , diaArrows  :: [Arrow]
  }
  deriving (Eq, Show)

-- | In the order of the source, so that the list can be read beside it.
sorted :: Diagram -> Diagram
sorted d = d
  { diaObjects = sortOn objPos (diaObjects d)
  , diaArrows  = sortOn arrPos (diaArrows d)
  }

-- | Each object's container, as the containment arrows give it.
containers :: Diagram -> M.Map Text Text
containers d = M.fromList [(arrTo a, arrFrom a) | a <- diaArrows d, arrMeaning a == Contains]

-- | JSON lines: the map, the objects, the arrows. A containment arrow is
-- written as the @within@ of what it leads to, its one place in every form.
encodeList :: Diagram -> BL.ByteString
encodeList d = BL.concat (map line (header : map object (diaObjects d) ++ map arrow relations))
  where
    line e    = encodingToLazyByteString e <> "\n"
    header    = pairs ("kind" .= ("map" :: Text) <> "name" .= diaName d)
    parents   = containers d
    relations = [a | a <- diaArrows d, arrMeaning a == Relates]

    object :: Object -> Encoding
    object o = pairs $
      "kind" .= (if objKind o == Box then "box" else "node" :: Text)
        <> "id" .= objId o
        <> may "label" (objLabel o)
        <> may "note" (objNote o)
        <> may "shape" (objShape o)
        <> may "within" (M.lookup (objId o) parents)
        <> "line" .= fst (objPos o)

    arrow :: Arrow -> Encoding
    arrow a = pairs $
      "kind" .= ("arc" :: Text)
        <> "from" .= arrFrom a
        <> "to" .= arrTo a
        <> may "label" (arrLabel a)
        <> flag "dash" (arrDash a)
        <> flag "thick" (arrThick a)
        <> (if arrHead a then mempty else "head" .= False)
        <> flag "both" (arrBoth a)
        <> "line" .= fst (arrPos a)

    may k     = maybe mempty (k .=)
    flag k on = if on then k .= True else mempty :: Series

-- | L0, which @direct@ takes: bare arcs, and an arrow with two heads as two.
toL0 :: Diagram -> L0
toL0 d = L0
  { l0Map   = diaName d
  , l0Nodes = [ Node (objId o) (objLabel o) "grey" (M.lookup (objId o) parents) False
              | o <- diaObjects d ]
  , l0Arcs  = concat [ (arrFrom a, arrTo a) : [(arrTo a, arrFrom a) | arrBoth a]
                     | a <- diaArrows d, arrMeaning a == Relates ]
  }
  where
    parents = containers d
