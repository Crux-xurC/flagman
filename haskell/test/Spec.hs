{-# LANGUAGE OverloadedStrings #-}

-- | Checks for L0 and for @undirect@ (directed L0 → L0).
module Main (main) where

import           Data.Text      (Text)
import           Flagman.Direct (undirect)
import           Flagman.L0     (Arc (..), L0 (..), Node (..), decodeL0)
import           System.Exit    (exitFailure)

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

l0Checks :: [(String, Bool)]
l0Checks =
  [ ("an arc without a name gets one", fmap l0Arcs (decodeL0 "{\"map\":\"m\",\"nodes\":[{\"id\":\"a\"},{\"id\":\"b\"}],\"arcs\":[[\"a\",\"b\"],{\"from\":\"a\",\"to\":\"b\"},{\"id\":\"x\",\"from\":\"b\",\"to\":\"a\"}]}")
        == Right [Arc "a_b" "a" "b", Arc "a_b_2" "a" "b", Arc "x" "b" "a"])
  ]

main :: IO ()
main = case [name | (name, False) <- l0Checks ++ undirectChecks] of
  []  -> putStrLn "ok"
  bad -> putStrLn ("failed: " <> show bad) >> exitFailure
