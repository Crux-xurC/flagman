{-# LANGUAGE OverloadedStrings #-}

-- | Checks for the importer (mermaid → L0) and for @undirect@ (directed L0 → L0).
module Main (main) where

import qualified Data.ByteString.Lazy.Char8 as BL
import           Data.Text       (Text)
import qualified Data.Text       as T
import           Flagman.Direct  (undirect)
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

-- --- undirect -------------------------------------------------------------

node, made :: Text -> Node
node i = Node i Nothing "grey" Nothing False
made i = Node i Nothing "grey" Nothing True

-- Two relations that met before @c@, a loop, a node in a container, and an arrow
-- drawn after the map was directed.
undirectChecks :: [(String, Bool)]
undirectChecks =
  [ ("undirect takes the made nodes out", undirect directed == source)
  , ("a map never directed stays", undirect source == source)
  , ("containment only", undirect (L0 "c" held [Arc "p_k" "p" "k"]) == L0 "c" held [])
  ]
  where
    held     = [node "p", (node "k") { nodeWithin = Just "p" }]
    source   = L0 "m" ([node "a", node "b", node "c"] ++ held)
                 [Arc "f1" "a" "c", Arc "f2" "b" "c", Arc "f3" "b" "b", Arc "f4" "a" "b"]
    directed = L0 "m" (l0Nodes source ++ map made ["f1", "f2", "f3", "c_merge"])
                 [ Arc "a_f1" "a" "f1", Arc "f1_c_merge" "f1" "c_merge", Arc "b_f2" "b" "f2"
                 , Arc "f2_c_merge" "f2" "c_merge", Arc "b_f3" "b" "f3", Arc "f3_b" "f3" "b"
                 , Arc "c_merge_c" "c_merge" "c", Arc "p_k" "p" "k", Arc "f4" "a" "b" ]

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
  , ("an arc without a name gets one", fmap l0Arcs (decodeL0 "{\"map\":\"m\",\"nodes\":[{\"id\":\"a\"},{\"id\":\"b\"}],\"arcs\":[[\"a\",\"b\"],{\"from\":\"a\",\"to\":\"b\"},{\"id\":\"x\",\"from\":\"b\",\"to\":\"a\"}]}")
        == Right [Arc "a_b" "a" "b", Arc "a_b_2" "a" "b", Arc "x" "b" "a"])
  ]

main :: IO ()
main = do
  let imported = fromMermaid sample
      checks   = importChecks imported ++ stageChecks ++ listChecks ++ undirectChecks
      bad      = [name | (name, ok) <- checks, not ok]
  if null bad
    then putStrLn "ok"
    else do
      putStrLn ("failed: " <> show bad)
      exitFailure
