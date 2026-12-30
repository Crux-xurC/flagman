//! `flagman import FILE…`: a diagram file, drawn as an SVG (docs/ptopmap.md#d-import);
//! `flagman open NAME`: the same diagram, as a map in a window.
//!
//! What a file holds is read by a program of its own, `abstract-nonsense`, which
//! makes JSON of it and says where that is. Here the list is laid out and drawn. All
//! of it is kept together, in `$XDG_DATA_HOME/flagman/imports/<name>/`; the file
//! itself is only read. For `import` no window, no hub and no display are needed.
//!
//! An `.svg`, or a folder of them, is icons (`icon.rs`).

use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::process::Command;

use serde_json::{json, Value};

use crate::{icon, render_svg, MapConfig, Page, Ui};

/// The view that a diagram of a format is drawn and opened in, when none is asked for.
fn usual_view(format: &str) -> &'static str {
    match format {
        "mermaid" => "color+contain", // its boxes are regions
        _ => crate::USUAL,
    }
}

/// Is there such a view? One use that another may not be beside is the hub's to refuse.
fn known_view(view: &str) -> Result<(), String> {
    let names: Vec<String> = crate::given_columns().into_iter().map(|(name, _)| name).collect();
    match view.split('+').map(str::trim).find(|u| !names.iter().any(|n| n == u)) {
        Some(u) => Err(format!("no view `{u}`; there are: {}, and several with a + between", names.join(", "))),
        None => Ok(()),
    }
}

/// Import each file, saying where its SVG is. False if one could not be read.
pub fn run(args: &[String]) -> bool {
    let (mut replace, mut view, mut files, mut wrong) = (false, None, Vec::new(), None);
    let mut rest = args.iter();
    while let Some(a) = rest.next() {
        match a.as_str() {
            "--replace" => replace = true,
            "--view" => match rest.next().map(|v| (v.replace(' ', ""), known_view(v))) {
                Some((v, Ok(()))) => view = Some(v),
                Some((_, Err(e))) => wrong = Some(e),
                None => wrong = Some("--view: which?".into()),
            },
            a if a.starts_with("--") => wrong = Some(format!("no option {a}")),
            _ => files.push(a),
        }
    }
    if let Some(why) = &wrong {
        eprintln!("flagman: {why}");
    }
    if files.is_empty() || wrong.is_some() {
        eprintln!("usage: flagman import [--view VIEW] FILE...   mermaid flowcharts, or Markdown with some; each is drawn as an SVG,");
        eprintln!("                                           and opened, in that view (contain, icon+contain ...)");
        eprintln!("       flagman import [--replace] ICON...     .svg files, or folders of them: icons, by their names");
        return false;
    }
    let mut all = true;
    for file in files {
        match import(Path::new(file), replace, view.as_deref()) {
            Ok((said, whole)) => {
                said.iter().for_each(|s| println!("{s}"));
                all &= whole;
            }
            Err(e) => {
                eprintln!("flagman: {file}: {e}");
                all = false;
            }
        }
    }
    all
}

/// What was made of one file or folder, to be said, and whether that is all of it.
fn import(path: &Path, replace: bool, view: Option<&str>) -> Result<(Vec<String>, bool), String> {
    let source = path.canonicalize().map_err(|e| e.to_string())?;
    let store = crate::data_dir().join("imports");
    // made aside and then put in place, so a file with a mistake in it leaves the
    // last good import as it was
    let new = store.join(format!(".new-{}", std::process::id()));
    let done = read(&source, &new.join("json")).and_then(|(lists, whole)| {
        if source.is_dir() || icon::is_one(&source) {
            let mut said = Vec::new();
            let mut all = whole;
            for list in lists {
                let list = std::fs::read_to_string(list).map_err(|e| e.to_string())?;
                let (line, kept) = icon::keep_all(&list, &icon::store(), replace)?;
                said.push(line);
                all &= kept;
            }
            return Ok((said, all));
        }
        let mut said = Vec::new();
        for list in lists {
            let name = list.file_stem().unwrap_or_default().to_string_lossy().into_owned();
            let home = home_of(&source, &name, &store);
            let aside = new.join("made");
            make(&source, &list, &name, &aside, view.map(String::from).or_else(|| asked_view(&home)))?;
            put(&aside, &home).map_err(|e| e.to_string())?;
            said.push(home.join(format!("{name}.svg")).display().to_string());
        }
        Ok((said, whole))
    });
    let _ = std::fs::remove_dir_all(&new);
    done
}

/// The JSON that `abstract-nonsense` (`$ABSTRACT_NONSENSE`) makes of a source, in the
/// folder `out`, and whether it took all of it. Which program reads which format is to be
/// chosen here, when there is another: the rest goes by the list, which says its `format`.
fn read(source: &Path, out: &Path) -> Result<(Vec<PathBuf>, bool), String> {
    const TOOL: &str = "abstract-nonsense";
    let tool = std::env::var_os("ABSTRACT_NONSENSE").unwrap_or_else(|| TOOL.into());
    let done = Command::new(&tool).arg("--out").arg(out).arg(source).output().map_err(|e| match e.kind() {
        std::io::ErrorKind::NotFound => format!("{} is not there: files are read by it (docs/how-to-use.md)", tool.to_string_lossy()),
        _ => format!("{} could not be run: {e}", tool.to_string_lossy()),
    })?;
    let said = String::from_utf8_lossy(&done.stderr);
    for line in said.lines() {
        eprintln!("flagman: {}", line.strip_prefix("abstract-nonsense: ").unwrap_or(line));
    }
    let made: Vec<PathBuf> = String::from_utf8_lossy(&done.stdout).lines().map(PathBuf::from).collect();
    if made.is_empty() {
        return Err("not imported".into());
    }
    Ok((made, done.status.success()))
}

/// Everything of one import, in the folder `new`.
fn make(source: &Path, list: &Path, name: &str, new: &Path, view: Option<String>) -> Result<(), String> {
    let text = |e: std::io::Error| e.to_string();
    std::fs::create_dir_all(new).map_err(text)?;
    std::fs::write(new.join(source.file_name().unwrap_or_default()), std::fs::read(source).map_err(text)?).map_err(text)?;
    std::fs::write(new.join(SOURCE), source.as_os_str().as_encoded_bytes()).map_err(text)?;
    let list = std::fs::read_to_string(list).map_err(text)?;
    std::fs::write(new.join(format!("{name}.list.jsonl")), &list).map_err(text)?;

    if let Some(view) = &view {
        std::fs::write(new.join(VIEW), view).map_err(text)?;
    }
    let mut ui = map_of(&list, view.as_deref())?;
    let several = several(&list);
    if several > 0 {
        eprintln!("flagman: {}: note: {several} of its containers hold several nodes; the command `whole` marks each as one whole", source.display());
    }
    if !ui.fit_all() {
        eprintln!("flagman: {}: some texts cover others", source.display());
    }
    render_svg(&mut ui, &new.join(format!("{name}.svg")), Page::Tight)
}

/// The view that was asked for when this was imported.
fn asked_view(home: &Path) -> Option<String> {
    std::fs::read_to_string(home.join(VIEW)).ok().map(|v| v.trim().to_string()).filter(|v| known_view(v).is_ok())
}

/// How many nodes of the list hold several.
fn several(list: &str) -> usize {
    let rows = list.lines().filter_map(|l| serde_json::from_str::<Value>(l).ok());
    let mut holds: HashMap<String, usize> = HashMap::new();
    for r in rows.filter(|r| r["kind"] == json!("contain")) {
        *holds.entry(r["from"].as_str().unwrap_or_default().into()).or_default() += 1;
    }
    holds.values().filter(|n| **n > 1).count()
}

/// The rows of an import, as a map that the window opens and the hub keeps. They are
/// made the first time only: from then on the map is a person's, and a later import
/// of the file does not touch it.
pub fn open(args: &[String]) -> Result<PathBuf, String> {
    let store = crate::data_dir().join("imports");
    let name = match args {
        [name] if !name.is_empty() && !name.starts_with('.') && !name.contains('/') => name,
        _ => return Err(format!("usage: flagman open NAME   an import, by its name{}", names(&store))),
    };
    let home = store.join(name);
    let rows = home.join(format!("{name}.nodes.jsonl"));
    if rows.exists() {
        return Ok(rows);
    }
    // (a second file of one name is in `<name>-2`, under its own name there)
    let list = std::fs::read_dir(&home).into_iter().flatten().flatten().map(|f| f.path())
        .find(|p| p.to_string_lossy().ends_with(".list.jsonl"))
        .ok_or_else(|| format!("no import is named {name}{}", names(&store)))?;
    let files = store_of(&std::fs::read_to_string(list).map_err(|e| e.to_string())?, asked_view(&home).as_deref())?;
    // the rows of `map` last: they say that it is whole
    for (what, text) in files {
        std::fs::write(home.join(format!("{name}.{what}")), text).map_err(|e| e.to_string())?;
    }
    Ok(rows)
}

fn names(store: &Path) -> String {
    let mut names: Vec<_> = std::fs::read_dir(store).into_iter().flatten().flatten()
        .map(|f| f.file_name().to_string_lossy().into_owned()).filter(|n| !n.starts_with('.')).collect();
    names.sort();
    if names.is_empty() { "; there is none yet".into() } else { format!("; there are: {}", names.join(", ")) }
}

/// The list as the hub's files, by the end of their names, in the order they are written:
/// the plain map, which is the copy; over it each use with the columns that are its own
/// (`uses.json`); the map's config; and `map`, each node where the SVG has it. A column of
/// no use stays in the list.
fn store_of(list: &str, view: Option<&str>) -> Result<Vec<(String, String)>, String> {
    let mut ui = map_of(list, view)?;
    ui.fit_all();
    let regions = ui.parents();
    let mut rows = rows_of(list)?;
    let head = rows.remove(0);
    for row in &mut rows {
        let id = row["id"].as_str().unwrap_or_default().to_string();
        if row["from"] == row["id"] && row["to"] == row["id"] && !regions.contains(&id) {
            if let Some(at) = ui.eff_at(&id) {
                row["at"] = json!(at);
            }
        }
    }
    let with = |columns: &[String]| -> String {
        let of = |row: &Value| -> Value {
            let own = row.as_object().into_iter().flatten();
            own.filter(|(c, _)| ["id", "from", "to"].contains(&c.as_str()) || columns.contains(c)).map(|(c, v)| (c.clone(), v.clone())).collect()
        };
        rows.iter().map(|r| format!("{}\n", of(r))).collect()
    };
    let mut files = vec![("plain.jsonl".to_string(), with(&[]))];
    let mut map = Vec::new();
    for (name, columns) in crate::given_columns() {
        if name == "map" {
            map = columns;
        } else if columns.iter().any(|c| rows.iter().any(|r| !r[c.as_str()].is_null())) {
            files.push((format!("{name}.jsonl"), with(&columns)));
        }
    }
    let view = view.unwrap_or_else(|| usual_view(head["format"].as_str().unwrap_or_default()));
    let cfg = json!({"name": ui.cfg.name, "lattice": "grid", "cell": ui.cfg.cell, "view": view});
    files.push(("map.json".into(), format!("{cfg}\n")));
    files.push(("nodes.jsonl".into(), with(&map)));
    Ok(files)
}

/// The file in an import that says what it was made from.
const SOURCE: &str = "source";
/// And the one that says in which view, if one was asked for.
const VIEW: &str = "view";

/// The import's folder: by the file's name, with a number if another file of that
/// name is there already. The same file goes to the same folder again.
fn home_of(source: &Path, name: &str, store: &Path) -> PathBuf {
    let ours = |dir: &PathBuf| match std::fs::read(dir.join(SOURCE)) {
        Ok(s) => s == source.as_os_str().as_encoded_bytes(),
        Err(_) => !dir.exists(),
    };
    std::iter::once(store.join(name))
        .chain((2..).map(|n| store.join(format!("{name}-{n}"))))
        .find(ours)
        .expect("the numbers do not end")
}

/// Move the files over the former ones; others in the folder stay.
fn put(new: &Path, home: &Path) -> std::io::Result<()> {
    std::fs::create_dir_all(home)?;
    for f in std::fs::read_dir(new)? {
        let f = f?;
        std::fs::rename(f.path(), home.join(f.file_name()))?;
    }
    Ok(())
}

/// The lines of a list, the first about the map. What an object is called (`label`) is its
/// `name` too, which the uses on `name` draw.
fn rows_of(list: &str) -> Result<Vec<Value>, String> {
    let mut rows = Vec::new();
    for line in list.lines() {
        let mut row: Value = serde_json::from_str(line).map_err(|e| e.to_string())?;
        if row["name"].is_null() && !row["label"].is_null() {
            row["name"] = row["label"].clone();
        }
        rows.push(row);
    }
    if rows.is_empty() { Err("an empty list".into()) } else { Ok(rows) }
}

/// The list as a map, every object seated, as the view has it. (`direct` and `flow` are made
/// when it is opened: the picture is of the diagram.)
fn map_of(list: &str, view: Option<&str>) -> Result<Ui, String> {
    let mut rows = rows_of(list)?;
    let head = rows.remove(0);
    let view = view.unwrap_or_else(|| usual_view(head["format"].as_str().unwrap_or_default()));
    let drawn: Vec<&str> = view.split('+').filter(|u| !["direct", "flow"].contains(u)).collect();
    let (nodes, arcs) = crate::split_rows(rows, drawn.contains(&"contain"))?;
    let cfg = json!({ "name": head["map"], "lattice": "grid", "cell": [64, 64], "view": if drawn.is_empty() { "map".into() } else { drawn.join("+") } });
    let mut cfg: MapConfig = serde_json::from_value(cfg).map_err(|e| e.to_string())?;
    cfg.arcs = arcs;
    let font = std::env::var("FLAGMAN_FONT").unwrap_or_else(|_| crate::FONT.to_string());
    let mut ui = Ui::new(cfg, nodes, font, None);
    for (id, at) in ui.by_boxes() {
        ui.set_at(&id, at);
    }
    ui.recompute_layout();
    Ok(ui)
}

#[cfg(test)]
mod tests {
    use super::*;

    const LIST: &str = r#"{"map":"m","format":"mermaid"}
{"id":"p","from":"p","to":"p","label":"Outer","box":true,"line":1}
{"id":"a","from":"a","to":"a","label":"A","shape":"round","line":2}
{"id":"q","from":"q","to":"q","label":"Inner","box":true,"line":3}
{"id":"b","from":"b","to":"b","line":4}
{"id":"c","from":"c","to":"c","line":5}
{"id":"f1","from":"a","to":"b","label":"text","dash":true,"both":true,"line":6}
{"id":"f2","from":"c","to":"c","thick":true,"line":7}
{"id":"f3","from":"p","to":"a","kind":"contain","line":2}
{"id":"f4","from":"p","to":"q","kind":"contain","line":3}
{"id":"f5","from":"q","to":"b","kind":"contain","line":4}
"#;

    #[test]
    fn a_list_becomes_a_map_with_every_part_drawn() {
        let mut ui = map_of(LIST, None).unwrap();
        assert_eq!((ui.nodes.len(), ui.cfg.arcs.len(), ui.cfg.name.as_str()), (5, 2, "m"));
        assert!(ui.cfg.arcs[0].both && ui.cfg.arcs[1].thick);
        assert!(ui.fit_cell() && !ui.intruded());
        // the regions nest, and do not touch what is outside them
        let regions = ui.regions();
        let of = |id: &str| regions.iter().find(|(p, _)| p == id).unwrap().1;
        let (p, q) = (of("p"), of("q"));
        assert!(p.x0 < q.x0 && p.y0 < q.y0 && q.x1 < p.x1 && q.y1 < p.y1);
        // each part leaves its mark on the picture
        let dir = std::env::temp_dir().join(format!("flagman-import-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let size = |ui: &mut Ui| {
            render_svg(ui, &dir.join("x.svg"), Page::Tight).unwrap();
            std::fs::metadata(dir.join("x.svg")).unwrap().len()
        };
        let whole = size(&mut ui);
        ui.cfg.arcs[0].label = None;
        let no_text = size(&mut ui);
        ui.cfg.arcs[0].both = false;
        let one_head = size(&mut ui);
        ui.cfg.arcs.pop();
        let no_loop = size(&mut ui);
        assert!(whole > no_text && no_text > one_head && one_head > no_loop);
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn an_import_opens_as_a_map_where_its_svg_has_it() {
        let files = store_of(LIST, None).unwrap();
        // the plain map first, `map` last, and between them the uses that were given something
        assert_eq!(files.iter().map(|(n, _)| n.as_str()).collect::<Vec<_>>(), ["plain.jsonl", "kind.jsonl", "name.jsonl", "map.json", "nodes.jsonl"]);
        let of = |i: usize| -> Vec<Value> { files[i].1.lines().map(|l| serde_json::from_str(l).unwrap()).collect() };
        let columns = |i: usize| of(i).iter().flat_map(|r| r.as_object().unwrap().keys().cloned().collect::<Vec<_>>()).collect::<std::collections::BTreeSet<_>>().into_iter().collect::<Vec<_>>().join(" ");
        assert_eq!([columns(0), columns(1), columns(2)], ["from id to", "from id kind to", "from id name to"]);
        assert_eq!(columns(4), "at both dash from id label thick to", "box, shape and line stay in the list");
        let (rows, map) = (of(4), &files[3].1);
        assert_eq!(rows.len(), LIST.lines().count() - 1, "the name is no row");
        let drawn = map_of(LIST, None).unwrap();
        for r in &rows {
            let id = r["id"].as_str().unwrap();
            let seated = ["a", "b", "c"].contains(&id);
            assert_eq!(r["at"], if seated { json!(drawn.eff_at(id).unwrap()) } else { Value::Null }, "{id}");
        }
        assert_eq!((&rows[1]["label"], &of(2)[1]["name"], &of(1)[8]["kind"]), (&json!("A"), &json!("A"), &json!("contain")));
        let map: MapConfig = serde_json::from_str(map).unwrap();
        assert_eq!((map.name.as_str(), map.view.as_str()), ("m", "color+contain"));
        assert_eq!(several(LIST), 1, "p holds a and q");
        assert!(open(&["../x".into()]).is_err() && open(&[]).is_err());
    }

    #[test]
    fn it_is_drawn_and_opened_in_the_view_asked_for() {
        // in `map` a container is a node, with a place, and what it says is an arrow
        let ui = map_of(LIST, Some("map")).unwrap();
        assert_eq!((ui.parents().len(), ui.cfg.arcs.len(), ui.cfg.view.as_str()), (0, 5, "map"));
        let files = store_of(LIST, Some("map")).unwrap();
        assert!(files.last().unwrap().1.lines().next().unwrap().contains("\"at\""));
        // frames are set by the names, which are the labels
        let ui = map_of(LIST, Some("text+contain")).unwrap();
        assert!(ui.outline("a").half()[0] > 0.0 && ui.regions().len() == 2);
        assert_eq!(map_of(LIST, Some("direct")).unwrap().cfg.view, "map");
        assert!(known_view("icon+contain").is_ok() && known_view("icon+gone").is_err() && known_view("").is_err());
    }

    #[test]
    fn arc_texts_are_given_room() {
        let mut list = String::from("{\"map\":\"m\"}\n");
        for i in 0..5 {
            list += &format!("{{\"id\":\"n{i}\",\"from\":\"n{i}\",\"to\":\"n{i}\",\"label\":\"node {i}\"}}\n");
        }
        for (a, b) in (0..5).flat_map(|a| (0..5).map(move |b| (a, b))).filter(|(a, b)| a != b) {
            list += &format!("{{\"id\":\"f{a}{b}\",\"from\":\"n{a}\",\"to\":\"n{b}\",\"label\":\"from {a} to {b}\"}}\n");
        }
        let mut ui = map_of(&list, None).unwrap();
        ui.fit_cell();
        assert!(ui.arc_texts(&ui.routes()).1 > 0, "the nodes alone leave too little");
        assert!(ui.fit_all());
        let (texts, crowded) = ui.arc_texts(&ui.routes());
        assert_eq!((texts.len(), crowded), (20, 0));
    }

    #[test]
    fn files_of_one_name_have_their_own_folders() {
        let store = std::env::temp_dir().join(format!("flagman-homes-{}", std::process::id()));
        let (one, two) = (Path::new("/x/図.mmd"), Path::new("/y/図.mmd"));
        let first = home_of(one, "図", &store);
        std::fs::create_dir_all(&first).unwrap();
        std::fs::write(first.join(SOURCE), one.as_os_str().as_encoded_bytes()).unwrap();
        assert_eq!(home_of(one, "図", &store), first);
        assert_eq!(home_of(two, "図", &store), store.join("図-2"));
        std::fs::remove_dir_all(store).unwrap();
    }
}
