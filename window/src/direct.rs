//! The view `direct`: the rows of the map, drawn with each arrow as a node. The rows
//! are not more than the map's (docs/ptopmap.md#d-views): what more is drawn is made
//! here from them, each time. An arrow `f1` from A to B is `A -> f1 -> B`; where two
//! or more arrive at B they meet in `B_merge` first. What contains, and an isomorphism, are bare arrows.

use crate::{ArcDef, Node};
use serde_json::json;
use std::collections::{HashMap, HashSet};

/// What a drawn node is of a row: the arrow of that id (`node`), or the merge before
/// that node (`merge`), and how far it stands from its own place.
#[derive(Clone, Debug, PartialEq)]
pub struct Part {
    pub row: String,
    pub column: &'static str,
    pub by: [f64; 2],
}

pub fn directed(mut nodes: Vec<Node>, arrows: Vec<ArcDef>) -> (Vec<Node>, Vec<ArcDef>) {
    let mut used: HashSet<String> = nodes.iter().map(|n| n.id.clone()).chain(arrows.iter().map(|a| a.id.clone())).collect();
    let mut fresh = |base: String| {
        let names = std::iter::once(base.clone()).chain((2..).map(|k| format!("{base}_{k}")));
        let id = names.into_iter().find(|id| !used.contains(id)).expect("there is no end of them");
        used.insert(id.clone());
        id
    };
    let within: HashMap<String, Option<String>> = nodes.iter().map(|n| (n.id.clone(), n.within.clone())).collect();
    let made = |id: String, within: Option<String>, part: Part| Node {
        id,
        at: None,
        color: "grey".into(),
        label: None,
        name: None,
        icon: None,
        within,
        kind: None,
        hidden: false,
        derived: json!(true),
        merge: None,
        part: Some(part),
    };

    let (mut merges, mut closing) = (Vec::new(), Vec::new());
    let mut into: HashMap<String, String> = HashMap::new();
    for n in &nodes {
        if let Some(by) = n.merge {
            let id = fresh(format!("{}_merge", n.id));
            closing.push((id.clone(), n.id.clone()));
            into.insert(n.id.clone(), id.clone());
            merges.push(made(id, n.within.clone(), Part { row: n.id.clone(), column: "merge", by }));
        }
    }
    let inside = nodes.iter().filter_map(|n| Some((n.within.clone()?, n.id.clone())));
    let bare: Vec<(String, String)> = closing.into_iter().chain(inside).collect();

    let mut arcs = Vec::new();
    for a in arrows {
        if matches!(a.kind.as_deref(), Some("contain" | "iso")) {
            arcs.push(a);
            continue;
        }
        let same = within.get(&a.from).zip(within.get(&a.to)).filter(|(p, q)| p == q);
        let part = Part { row: a.id.clone(), column: "node", by: a.node.unwrap_or_default() };
        let mut node = made(a.id.clone(), same.and_then(|(p, _)| p.clone()), part);
        (node.color, node.label, node.hidden) = (a.color.clone().unwrap_or(node.color), a.label.clone(), a.hidden);
        let to = into.get(&a.to).unwrap_or(&a.to).clone();
        // the arrow's look goes to both halves, its words to its node
        for (from, to) in [(a.from.clone(), a.id.clone()), (a.id.clone(), to)] {
            let id = fresh(format!("{from}_{to}"));
            arcs.push(ArcDef { id, from, to, label: None, kind: None, color: None, node: None, ..a });
        }
        nodes.push(node);
    }
    nodes.extend(merges);
    for (from, to) in bare {
        let id = fresh(format!("{from}_{to}"));
        arcs.push(ArcDef { id, from, to, head: true, dash: false, thick: false, both: false, label: None, kind: None, hidden: false, color: None, node: None });
    }
    (nodes, arcs)
}
