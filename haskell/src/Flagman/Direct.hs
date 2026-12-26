{-# LANGUAGE OverloadedStrings #-}

-- | @direct@: the directed-graph transform (docs/ptopmap.md#d-pipeline, step 2).
--
-- The structural part, done here and deterministic:
--
--   * __reify__ — each arc @(A, B)@ becomes the derived node of its own
--     id @r@ (docs#d-identity) with arcs @A → r@ and @r → B@, so a relation is a node, drawn @A → (r) → B@
--     (docs#d-uniform-node);
--   * __merge__ — where two or more reified relations target the same node, a
--     derived merge node collects them: the relations point at the merge, and
--     the merge points at the node (docs#d-uniform-node);
--   * __within__ — a source node's @within: P@ is itself a connection, the
--     parent's inclusion morphism onto the child (docs#d-containment-morphism),
--     so it is emitted as a plain arc @P → child@. Kept a bare arc (not reified,
--     not merged): it is structural inclusion, and as one of @P@'s arcs it takes
--     a slot in @P@'s ring. The @within@ field stays as the source of truth for
--     write-back; the arc is derived from it. A derived node also inherits a
--     parent when its two neighbours agree, but only as a drawing hint — no
--     containment arc is emitted for it.
--
-- Every node @direct@ makes is marked @derived@ (docs#d-provenance). A
-- relation node has its arrow's id; a merge (@B_merge@) and the arcs (@A_r@) are
-- named from what they join, with a numeric suffix on a clash, so the output is a
-- pure function of the input.
--
-- @direct@ is __idempotent__: it first takes an already directed map back to its
-- source diagram ('undirect'), so running it again, or after new arcs were
-- added, derives the same nodes afresh instead of reifying the reified.
--
-- @direct@ settles the graph; the picture comes later, and in stages. The
-- @derived@ flag is what lets @place@ stage it (docs/issues.md): the
-- mermaid-known nodes (@derived = false@) are seated first — equidistant around
-- their parent, the ring-split-into-N of docs#d-uniform-node — and only then are
-- the relation and merge nodes (@derived = true@, not in the table) seated from
-- where those landed. So the seed coordinate @at@ and each arc's route
-- parameters (its \"answers\", as in self_tools' @fire@) are not set here.
module Flagman.Direct
  ( direct
  , undirect
  ) where

import           Data.List       (foldl', mapAccumL, nub)
import qualified Data.Map.Strict as M
import           Data.Maybe      (mapMaybe)
import qualified Data.Set        as S
import           Data.Text       (Text)
import qualified Data.Text       as T
import           Flagman.L0      (Arc (..), L0 (..), Node (..), freshId)

-- | Reify every edge, then merge the relations that converge. Fails if an arc
-- endpoint or a @within@ names a node that is not in the map.
direct :: L0 -> Either String L0
direct input = do
  let l0       = undirect input
      srcNodes = l0Nodes l0
      ids0     = S.fromList (map nodeId srcNodes)
      withinOf = M.fromList [(nodeId n, nodeWithin n) | n <- srcNodes]
      -- ids are shared by nodes and arcs: one name, one thing
      (_, relations) = mapAccumL named ids0 (l0Arcs l0)
      named used r   = let i = freshId (arcId r) used in (S.insert i used, r { arcId = i })
  mapM_ (checkId ids0 "arc endpoint") (concatMap (\r -> [arcFrom r, arcTo r]) (l0Arcs l0))
  mapM_ (checkId ids0 "within") (mapMaybe nodeWithin srcNodes)
  let (relNodes, reifiedArcs)       = reify withinOf relations
      used1                         = S.union ids0 (S.fromList (map arcId relations))
      (mrgNodes, mergedArcs, used2) = mergeConverging withinOf used1 reifiedArcs
      -- Containment as a connection: one parent→child arc per source node's
      -- @within@ (docs#d-containment-morphism). Added after reify and merge, so
      -- it stays a bare arc and never spawns a merge of a parent's children.
      containArcs = [(p, nodeId n) | n <- srcNodes, Just p <- [nodeWithin n]]
  pure
    l0
      { l0Nodes = srcNodes ++ relNodes ++ mrgNodes
      , l0Arcs  = snd (mapAccumL joined used2 (mergedArcs ++ containArcs))
      }
  where
    joined used (a, b) = let i = freshId (a <> "_" <> b) used in (S.insert i used, Arc i a b)

-- | The source diagram of a directed map: drop the derived nodes, join each path
-- through them back into one arc, which has the relation node's id, and drop the bare containment arcs (they are
-- re-derived from @within@). A map that was never directed is returned as is.
--
-- In a directed map a bare arc @P → child@ is containment, as a relation between
-- the two would have been reified. An arc that names an unknown node is kept, so
-- @direct@ still reports it.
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

-- | Each arc @r : a → b@ → the node @r@ and arcs @a → r@, @r → b@.
reify
  :: M.Map Text (Maybe Text)  -- ^ each node's parent, for within inheritance
  -> [Arc]
  -> ([Node], [(Text, Text)])
reify withinOf rs = (map node rs, concat [[(a, r), (r, b)] | Arc r a b <- rs])
  where
    node (Arc r a b) =
      Node r Nothing "grey" (sharedParent (M.lookup a withinOf) (M.lookup b withinOf)) True

-- | Where @n@ arcs (@n >= 2@) share a target, route them through a merge node.
-- Only the reified relations ever share a target, so this fires on the map's
-- real nodes, not on the one-in-one-out relation nodes.
mergeConverging
  :: M.Map Text (Maybe Text)
  -> S.Set Text
  -> [(Text, Text)]
  -> ([Node], [(Text, Text)], S.Set Text)
mergeConverging withinOf used0 arcs =
  (reverse mnodesRev, redirected ++ closing, used1)
  where
    inDeg      = M.fromListWith (+) [(b, 1 :: Int) | (_, b) <- arcs]
    targets    = nub [b | (_, b) <- arcs]                      -- first-seen order
    converging = [t | t <- targets, M.findWithDefault 0 t inDeg >= 2]

    (mergeMap, mnodesRev, used1) = foldl' assign (M.empty, [], used0) converging
    assign (mm, ns, u) t =
      let mid = freshId (t <> "_merge") u
          par = M.findWithDefault Nothing t withinOf
          n   = Node mid Nothing "grey" par True
      in (M.insert t mid mm, n : ns, S.insert mid u)

    redirect (x, t) = maybe (x, t) (\mid -> (x, mid)) (M.lookup t mergeMap)
    redirected = map redirect arcs
    closing    = [(mergeMap M.! t, t) | t <- converging]

-- | A derived node sits in the parent its two neighbours share; none if they
-- disagree (one side 'Nothing', or two different parents).
sharedParent :: Maybe (Maybe Text) -> Maybe (Maybe Text) -> Maybe Text
sharedParent (Just pa) (Just pb) | pa == pb = pa
sharedParent _ _                            = Nothing

checkId :: S.Set Text -> String -> Text -> Either String ()
checkId ids what i
  | i `S.member` ids = Right ()
  | otherwise        = Left (what <> " names an unknown node: " <> T.unpack i)
