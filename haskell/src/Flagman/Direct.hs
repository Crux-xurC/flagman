{-# LANGUAGE OverloadedStrings #-}

-- | @direct@: the directed-graph transform (docs/ptopmap.md#d-pipeline, step 2).
--
-- The structural part, done here and deterministic:
--
--   * __reify__ — each arc @(A, B)@ becomes a derived relation node @r@ with
--     arcs @A → r@ and @r → B@, so a relation is a node, drawn @A → (r) → B@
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
-- Every node @direct@ makes is marked @derived@ (docs#d-provenance). Ids are
-- minted from the endpoints (@A_B@, @B_merge@) with a numeric suffix on a clash,
-- so the output is a pure function of the input.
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

import           Data.List       (foldl', nub)
import qualified Data.Map.Strict as M
import           Data.Maybe      (mapMaybe)
import qualified Data.Set        as S
import           Data.Text       (Text)
import qualified Data.Text       as T
import           Flagman.L0      (L0 (..), Node (..))

-- | Reify every edge, then merge the relations that converge. Fails if an arc
-- endpoint or a @within@ names a node that is not in the map.
direct :: L0 -> Either String L0
direct input = do
  let l0       = undirect input
      srcNodes = l0Nodes l0
      ids0     = S.fromList (map nodeId srcNodes)
      withinOf = M.fromList [(nodeId n, nodeWithin n) | n <- srcNodes]
  mapM_ (checkId ids0 "arc endpoint") (concatMap (\(a, b) -> [a, b]) (l0Arcs l0))
  mapM_ (checkId ids0 "within") (mapMaybe nodeWithin srcNodes)
  let (relNodes, reifiedArcs, used1) = reify withinOf ids0 (l0Arcs l0)
      (mrgNodes, mergedArcs, _)      = mergeConverging withinOf used1 reifiedArcs
      -- Containment as a connection: one parent→child arc per source node's
      -- @within@ (docs#d-containment-morphism). Added after reify and merge, so
      -- it stays a bare arc and never spawns a merge of a parent's children.
      containArcs = [(p, nodeId n) | n <- srcNodes, Just p <- [nodeWithin n]]
  pure
    l0
      { l0Nodes = srcNodes ++ relNodes ++ mrgNodes
      , l0Arcs  = mergedArcs ++ containArcs
      }

-- | The source diagram of a directed map: drop the derived nodes, join each path
-- through them back into one arc, and drop the bare containment arcs (they are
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
    directed    = not (S.null derivedIds) || all (`S.member` containment) (l0Arcs l0)
    outs        = M.fromListWith (flip (++)) [(a, [b]) | (a, b) <- l0Arcs l0]

    contract (a, b)
      | a `S.member` derivedIds       = []
      | (a, b) `S.member` containment = []
      | otherwise                     = [(a, t) | t <- follow S.empty b]
    follow seen x
      | x `S.notMember` derivedIds = [x]
      | x `S.member` seen          = []
      | otherwise = concatMap (follow (S.insert x seen)) (M.findWithDefault [] x outs)

-- | Each arc @(a, b)@ → a relation node @r@ and arcs @a → r@, @r → b@.
reify
  :: M.Map Text (Maybe Text)  -- ^ each node's parent, for within inheritance
  -> S.Set Text               -- ^ ids already taken
  -> [(Text, Text)]
  -> ([Node], [(Text, Text)], S.Set Text)
reify withinOf = go [] []
  where
    go relAcc arcAcc used [] = (reverse relAcc, reverse arcAcc, used)
    go relAcc arcAcc used ((a, b) : rest) =
      let rid   = freshId (a <> "_" <> b) used
          used' = S.insert rid used
          par   = sharedParent (M.lookup a withinOf) (M.lookup b withinOf)
          rnode = Node rid Nothing "grey" par True
      in go (rnode : relAcc) ((rid, b) : (a, rid) : arcAcc) used' rest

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

-- | @base@ if free, else @base_2@, @base_3@, … — a deterministic fresh id.
freshId :: Text -> S.Set Text -> Text
freshId base used
  | not (base `S.member` used) = base
  | otherwise                  = go (2 :: Int)
  where
    go k =
      let cand = base <> "_" <> T.pack (show k)
      in if cand `S.member` used then go (k + 1) else cand

checkId :: S.Set Text -> String -> Text -> Either String ()
checkId ids what i
  | i `S.member` ids = Right ()
  | otherwise        = Left (what <> " names an unknown node: " <> T.unpack i)
