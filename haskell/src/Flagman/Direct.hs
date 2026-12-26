{-# LANGUAGE OverloadedStrings #-}

-- | The way back from a map that @direct@ was written over, as stores had it before
-- the views (docs/ptopmap.md#d-views). There an arrow @f1 : A → B@ was the node @f1@
-- with the arcs @A → f1@ and @f1 → B@, arrows that met before @B@ had a node
-- @B_merge@, both marked @derived@, and containment was a bare arc. @direct@ itself
-- adds no rows any more: the hub fills its columns, and the window draws it.
module Flagman.Direct
  ( undirect
  ) where

import qualified Data.Map.Strict as M
import qualified Data.Set        as S
import           Flagman.L0      (Arc (..), L0 (..), Node (..))

-- | The source diagram of a directed map: drop the derived nodes, join each path
-- through them back into one arc, which has the relation node's id, and drop the bare
-- containment arcs (@within@ says the same). A map that was never directed is
-- returned as is.
--
-- In a directed map a bare arc @P → child@ is containment, as a relation between
-- the two would have been reified. An arc that names an unknown node is kept.
undirect :: L0 -> L0
undirect l0
  | directed  = l0 { l0Nodes = srcNodes, l0Arcs = concatMap contract (l0Arcs l0) }
  | otherwise = l0
  where
    srcNodes    = filter (not . nodeDerived) (l0Nodes l0)
    derivedIds  = S.fromList [nodeId n | n <- l0Nodes l0, nodeDerived n]
    containment = S.fromList [(p, nodeId n) | n <- srcNodes, Just p <- [nodeWithin n]]
    -- With no derived node, only a map of nothing but containment is directed.
    directed    = not (S.null derivedIds) || all contains (l0Arcs l0)
    outs        = M.fromListWith (flip (++)) [(a, [b]) | Arc _ a b <- l0Arcs l0]
    contains r  = (arcFrom r, arcTo r) `S.member` containment

    contract r@(Arc _ a b)
      | a `S.member` derivedIds = []
      | contains r              = []
      | b `S.member` derivedIds = [Arc b a t | t <- follow S.empty b]
      | otherwise               = [r]
    follow seen x
      | x `S.notMember` derivedIds = [x]
      | x `S.member` seen          = []
      | otherwise = concatMap (follow (S.insert x seen)) (M.findWithDefault [] x outs)
