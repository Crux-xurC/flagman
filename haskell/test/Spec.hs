{-# LANGUAGE OverloadedStrings #-}

-- | A tiny mermaid → L0 check for the importer.
module Main (main) where

import           Data.Text      (Text)
import qualified Data.Text      as T
import           Flagman.L0     (L0 (..), Node (..))
import           Flagman.Mermaid (fromMermaid)
import           System.Exit    (exitFailure)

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

main :: IO ()
main =
  case fromMermaid sample of
    Left e -> putStrLn ("parse failed: " <> e) >> exitFailure
    Right l0 -> do
      let ids = map nodeId (l0Nodes l0)
          labelOf i = lookup i [(nodeId n, nodeLabel n) | n <- l0Nodes l0]
          withinOf i = lookup i [(nodeId n, nodeWithin n) | n <- l0Nodes l0]
          checks =
            [ ("map name", l0Map l0 == "orders")
            , ("node order", ids == ["acc", "place", "ord", "svc"])
            , ("arcs", l0Arcs l0 == [("acc", "place"), ("place", "ord")])
            , ("acc label", labelOf "acc" == Just (Just "Account"))
            , ("ord within svc", withinOf "ord" == Just (Just "svc"))
            , ("svc has no parent", withinOf "svc" == Just Nothing)
            ]
          bad = [name | (name, ok) <- checks, not ok]
      if null bad
        then putStrLn "ok"
        else do
          putStrLn ("failed: " <> show bad)
          print (ids, l0Arcs l0)
          exitFailure
