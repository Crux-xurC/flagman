{-# LANGUAGE OverloadedStrings #-}

-- | Checks for the importer (mermaid → L0) and for @direct@ (L0 → directed L0).
module Main (main) where

import           Data.List       (sort)
import qualified Data.ByteString.Lazy.Char8 as BL
import           Data.Text       (Text)
import qualified Data.Text       as T
import           Flagman.Direct  (direct, undirect)
import           Flagman.L0      (Arc (..), L0 (..), Node (..), decodeL0)
import           Flagman.List
import           Flagman.Mermaid (fromMermaid, readMermaid)
import           System.Exit     (exitFailure)

-- --- the importer ---------------------------------------------------------

sample :: Text
sample =
  T.unlines
    [ "%% map: orders"
    , "flowchart TD"
    , "  acc[Account] --> place"
    , "  place --> ord[Order]"
    , "  subgraph svc"
    , "    ord"
    , "  end"
    ]

importChecks :: Either String L0 -> [(String, Bool)]
importChecks (Left e) = [("import parses (" <> e <> ")", False)]
importChecks (Right l0) =
  let ids      = map nodeId (l0Nodes l0)
      labelOf i = lookup i [(nodeId n, nodeLabel n) | n <- l0Nodes l0]
      withinOf i = lookup i [(nodeId n, nodeWithin n) | n <- l0Nodes l0]
  in [ ("map name", l0Map l0 == "orders")
     , ("node order", ids == ["acc", "place", "ord", "svc"])
     , ("arcs", l0Arcs l0 == [Arc "f1" "acc" "place", Arc "f2" "place" "ord"])
     , ("acc label", labelOf "acc" == Just (Just "Account"))
     , ("ord within svc", withinOf "ord" == Just (Just "svc"))
     , ("svc has no parent", withinOf "svc" == Just Nothing)
     , ("nothing derived at import", not (any nodeDerived (l0Nodes l0)))
     ]

-- --- the stages ----------------------------------------------------------

chart :: [Text] -> Either [Problem] ([Problem], Diagram)
chart = readMermaid "m" . T.unlines . ("flowchart LR" :)

-- (from, to, contains) of every arrow
ends :: Either [Problem] ([Problem], Diagram) -> [(Text, Text, Bool)]
ends = either (const []) (map (\a -> (arrFrom a, arrTo a, arrMeaning a == Contains)) . diaArrows . snd)

stageChecks :: [(String, Bool)]
stageChecks =
  [ ("a label that looks like an arrow", ends (chart ["a[\"x --> y\"] --> b"]) == [("a", "b", False)])
  , ("each of a group to each of the next", ends (chart ["a & b --> c -.-> d"])
        == [("a", "c", False), ("b", "c", False), ("c", "d", False)])
  , ("text either way", map arrLabel (either (const []) (diaArrows . snd) (chart ["a -- yes --> b -->|no| c"]))
        == [Just "yes", Just "no"])
  , ("a box contains what stands in it, and boxes nest",
        ends (chart ["subgraph p", "subgraph q", "a", "end", "end"]) == [("p", "q", True), ("q", "a", True)])
  , ("the inner box keeps what the outer names too",
        [x | x@(_, "a", _) <- ends (chart ["subgraph p", "a", "subgraph q", "a", "end", "end"])] == [("q", "a", True)])
  , ("set notation contains, in both directions",
        ends (chart ["a -->|∈| s", "s -->|∋| b"]) == [("s", "a", True), ("s", "b", True)])
  , ("said by two methods, it is one", ends (chart ["subgraph s", "a", "end", "a -->|∈| s"]) == [("s", "a", True)])
  , ("one container each, with a note", let r = chart ["subgraph s", "a", "end", "a -->|∈| t"]
        in ends r == [("s", "a", True)] && either (const False) (any ((== 5) . problemLine) . fst) r)
  , ("no container in itself", ends (chart ["a -->|∈| b", "b -->|∈| a"]) == [("b", "a", True)])
  , ("small print is a note", either (const []) (map (\o -> (objLabel o, objNote o)) . diaObjects . snd)
        (chart ["a[\"f/2<br><small>gives #lt;id#gt;</small>\"]"]) == [(Just "f/2", Just "gives <id>")])
  , ("the source's order", either (const []) (map objId . diaObjects . snd) (chart ["z --> m", "subgraph b", "a", "end"])
        == ["z", "m", "b", "a"])
  , ("every line not understood is named",
        either (map problemLine) (const []) (chart ["a --> b", "a ->> b", "c[open", "a -->", "end"]) == [3, 4, 5, 6])
  , ("a box must close", either (map problemLine) (const []) (chart ["subgraph s", "a"]) == [2])
  , ("another kind of diagram is refused", either (map problemLine) (const []) (readMermaid "m" "sequenceDiagram") == [1])
  , ("an id only in an arrow is noted", either (const []) (map problemLine . fst) (chart ["a[A]", "b", "a --> b", "a --> bb"]) == [5])
  ]

-- --- direct ---------------------------------------------------------------

-- Two relations converge on @c@, so @direct@ should reify both and insert a
-- merge node in front of @c@.
converge :: Text
converge =
  T.unlines
    [ "%% map: conv"
    , "flowchart TD"
    , "  a --> c"
    , "  b --> c"
    ]

directChecks :: Either String L0 -> [(String, Bool)]
directChecks (Left e) = [("direct runs (" <> e <> ")", False)]
directChecks (Right l0) =
  let ids      = sort (map nodeId (l0Nodes l0))
      derived  = sort [nodeId n | n <- l0Nodes l0, nodeDerived n]
      arcs     = sort (l0Arcs l0)
      intoC    = [x | Arc _ x "c" <- l0Arcs l0]
      derivedOf i = lookup i [(nodeId n, nodeDerived n) | n <- l0Nodes l0]
  in [ ("source nodes kept", all (`elem` ids) ["a", "b", "c"])
     , ("relations reified", all (`elem` ids) ["f1", "f2"])
     , ("merge inserted", "c_merge" `elem` ids)
     , ("the three new nodes are derived", derived == ["c_merge", "f1", "f2"])
     , ("sources not derived", all (\i -> derivedOf i == Just False) ["a", "b", "c"])
     , ("c fed only by its merge", intoC == ["c_merge"])
     , ( "arcs rewired"
       , arcs
           == sort
                [ Arc "a_f1" "a" "f1"
                , Arc "f1_c_merge" "f1" "c_merge"
                , Arc "b_f2" "b" "f2"
                , Arc "f2_c_merge" "f2" "c_merge"
                , Arc "c_merge_c" "c_merge" "c"
                ]
       )
     ]

-- --- runner ---------------------------------------------------------------

-- @direct@ turns a source node's @within@ into a parent→child containment arc,
-- kept bare (never reified, never merged).
containChecks :: Either String L0 -> [(String, Bool)]
containChecks (Left e) = [("direct runs on the orders map (" <> e <> ")", False)]
containChecks (Right l0) =
  let arcs = l0Arcs l0
      ids  = map nodeId (l0Nodes l0)
  in [ ("containment is an arc svc->ord", Arc "svc_ord" "svc" "ord" `elem` arcs)
     , ("svc gained no merge (one child)", "svc_merge" `notElem` ids)
     , ("only the arrows are reified", ids == ["acc", "place", "ord", "svc", "f1", "f2"])
     ]

-- @direct@ is idempotent, and @undirect@ takes its result back to the source.
idempotentChecks :: String -> Either String L0 -> [(String, Bool)]
idempotentChecks name src =
  [ (name <> ": direct twice = once", (src >>= direct >>= direct) == once && ok once)
  , (name <> ": undirect inverts direct", fmap undirect once == src)
  ]
  where
    once = src >>= direct
    ok   = either (const False) (const True)

-- An arc added to an already directed map is reified; the rest is unchanged.
addArcCheck :: [(String, Bool)]
addArcCheck =
  [ ( "arc added after direct = arc added before"
    , (src >>= direct >>= direct . add) == (src >>= direct . add)
    )
  ]
  where
    src    = fromMermaid converge
    add l0 = l0 { l0Arcs = l0Arcs l0 ++ [Arc "f3" "a" "b"] }

-- Every line but the first is an arrow; a point goes from itself to itself.
listChecks :: [(String, Bool)]
listChecks =
  [ ("the list", either (const "") (encodeList . snd) (chart ["f1[F] -->|go| b", "subgraph s", "b", "end", "b --> b"])
        == BL.unlines
             [ "{\"map\":\"m\"}"
             , "{\"id\":\"f1\",\"from\":\"f1\",\"to\":\"f1\",\"label\":\"F\",\"shape\":\"square\",\"line\":2}"
             , "{\"id\":\"b\",\"from\":\"b\",\"to\":\"b\",\"line\":2}"
             , "{\"id\":\"s\",\"from\":\"s\",\"to\":\"s\",\"label\":\"s\",\"box\":true,\"line\":3}"
             , "{\"id\":\"f2\",\"from\":\"f1\",\"to\":\"b\",\"label\":\"go\",\"line\":2}"
             , "{\"id\":\"f3\",\"from\":\"b\",\"to\":\"b\",\"line\":6}"
             , "{\"id\":\"f4\",\"from\":\"s\",\"to\":\"b\",\"in\":true,\"line\":4}"
             ])
  , ("two arrows between one pair are two nodes", fmap (map nodeId . l0Nodes) (fromMermaid "graph LR\na --> b\na --> b" >>= direct)
        == Right ["a", "b", "f1", "f2", "b_merge"])
  , ("an arc without a name gets one", fmap l0Arcs (decodeL0 "{\"map\":\"m\",\"nodes\":[{\"id\":\"a\"},{\"id\":\"b\"}],\"arcs\":[[\"a\",\"b\"],{\"from\":\"a\",\"to\":\"b\"},{\"id\":\"x\",\"from\":\"b\",\"to\":\"a\"}]}")
        == Right [Arc "a_b" "a" "b", Arc "a_b_2" "a" "b", Arc "x" "b" "a"])
  ]

main :: IO ()
main = do
  let imported = fromMermaid sample
      directed = fromMermaid converge >>= direct
      contained = fromMermaid sample >>= direct
      checks   = importChecks imported ++ stageChecks ++ listChecks ++ directChecks directed ++ containChecks contained
                   ++ idempotentChecks "converge" (fromMermaid converge)
                   ++ idempotentChecks "orders" imported
                   ++ idempotentChecks "containment only"
                        (Right (L0 "c" [ Node "p" Nothing "grey" Nothing False
                                       , Node "k" Nothing "grey" (Just "p") False ] []))
                   ++ addArcCheck
      bad      = [name | (name, ok) <- checks, not ok]
  if null bad
    then putStrLn "ok"
    else do
      putStrLn ("failed: " <> show bad)
      exitFailure
