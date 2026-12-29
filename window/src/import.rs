//! `flagman import FILE…`: a diagram file, drawn as an SVG (docs/ptopmap.md#d-import);
//! `flagman open NAME`: the same diagram, as a map in a window.
//!
//! What a file holds is read by a program of its own, `abstract-nonsense`, which
//! makes JSON of it and says where that is. Here the list is laid out and drawn. All
//! of it is kept together, in `$XDG_DATA_HOME/flagman/imports/<name>/`; the file
//! itself is only read. For `import` no window, no hub and no display are needed.
//!
//! An `.svg`, or a folder of them, is icons (`icon.rs`).

use std::path::{Path, PathBuf};
use std::process::Command;

use serde_json::{json, Value};

use crate::{icon, render_svg, MapConfig, Page, Ui};

/// Import each file, saying where its SVG is. False if one could not be read.
pub fn run(args: &[String]) -> bool {
    let (flags, files): (Vec<&String>, Vec<&String>) = args.iter().partition(|a| a.starts_with("--"));
    if files.is_empty() || flags.iter().any(|f| *f != "--replace") {
        eprintln!("usage: flagman import FILE...              mermaid flowcharts, or Markdown with some; each is drawn as an SVG");
        eprintln!("       flagman import [--replace] ICON...   .svg files, or folders of them: icons, by their names");
        return false;
    }
    let mut all = true;
    for file in files {
        match import(Path::new(file), !flags.is_empty()) {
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
fn import(path: &Path, replace: bool) -> Result<(Vec<String>, bool), String> {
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
            make(&source, &list, &name, &aside)?;
            put(&aside, &home).map_err(|e| e.to_string())?;
            said.push(home.join(format!("{name}.svg")).display().to_string());
        }
        Ok((said, whole))
    });
    let _ = std::fs::remove_dir_all(&new);
    done
}

/// The JSON that `abstract-nonsense` (`$ABSTRACT_NONSENSE`) makes of a source, in the
/// folder `out`, and whether it took all of it.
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
fn make(source: &Path, list: &Path, name: &str, new: &Path) -> Result<(), String> {
    let text = |e: std::io::Error| e.to_string();
    std::fs::create_dir_all(new).map_err(text)?;
    std::fs::write(new.join(source.file_name().unwrap_or_default()), std::fs::read(source).map_err(text)?).map_err(text)?;
    std::fs::write(new.join(SOURCE), source.as_os_str().as_encoded_bytes()).map_err(text)?;
    let list = std::fs::read_to_string(list).map_err(text)?;
    std::fs::write(new.join(format!("{name}.list.jsonl")), &list).map_err(text)?;

    let mut ui = map_of(&list)?;
    if !ui.fit_all() {
        eprintln!("flagman: {}: some texts cover others", source.display());
    }
    render_svg(&mut ui, &new.join(format!("{name}.svg")), Page::Tight)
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
    let (text, map) = store_of(&std::fs::read_to_string(list).map_err(|e| e.to_string())?)?;
    // the rows last: they say that it is whole
    std::fs::write(home.join(format!("{name}.map.json")), map).map_err(|e| e.to_string())?;
    std::fs::write(&rows, text).map_err(|e| e.to_string())?;
    Ok(rows)
}

fn names(store: &Path) -> String {
    let mut names: Vec<_> = std::fs::read_dir(store).into_iter().flatten().flatten()
        .map(|f| f.file_name().to_string_lossy().into_owned()).filter(|n| !n.starts_with('.')).collect();
    names.sort();
    if names.is_empty() { "; there is none yet".into() } else { format!("; there are: {}", names.join(", ")) }
}

/// The list as the hub's two files: the rows, each node where the SVG has it, and the
/// map's config.
fn store_of(list: &str) -> Result<(String, String), String> {
    let mut ui = map_of(list)?;
    ui.fit_all();
    let boxes = ui.parents();
    let mut rows = String::new();
    for line in list.lines().skip(1) {
        let mut row: Value = serde_json::from_str(line).map_err(|e| e.to_string())?;
        let id = row["id"].as_str().unwrap_or_default().to_string();
        if row["from"] == row["id"] && row["to"] == row["id"] && !boxes.contains(&id) {
            if let Some(at) = ui.eff_at(&id) {
                row["at"] = json!(at);
            }
        }
        rows += &format!("{row}\n");
    }
    let map = json!({"name": ui.cfg.name, "lattice": "grid", "cell": ui.cfg.cell, "view": "map"});
    Ok((rows, format!("{map}\n")))
}

/// The file in an import that says what it was made from.
const SOURCE: &str = "source";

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

/// The list as a map, every object seated.
fn map_of(list: &str) -> Result<Ui, String> {
    let mut rows = Vec::new();
    for line in list.lines() {
        rows.push(serde_json::from_str::<Value>(line).map_err(|e| e.to_string())?);
    }
    // the first line has the map's name
    let name = if rows.is_empty() { json!("map") } else { rows.remove(0)["map"].take() };
    let (nodes, arcs) = crate::split_rows(rows)?;
    let cfg = json!({ "name": name, "lattice": "grid", "cell": [64, 64] });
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

    const LIST: &str = r#"{"map":"m"}
{"id":"p","from":"p","to":"p","label":"Outer","box":true,"line":1}
{"id":"a","from":"a","to":"a","label":"A","shape":"round","line":2}
{"id":"q","from":"q","to":"q","label":"Inner","box":true,"line":3}
{"id":"b","from":"b","to":"b","line":4}
{"id":"c","from":"c","to":"c","line":5}
{"id":"f1","from":"a","to":"b","label":"text","dash":true,"both":true,"line":6}
{"id":"f2","from":"c","to":"c","thick":true,"line":7}
{"id":"f3","from":"p","to":"a","in":true,"line":2}
{"id":"f4","from":"p","to":"q","in":true,"line":3}
{"id":"f5","from":"q","to":"b","in":true,"line":4}
"#;

    #[test]
    fn a_list_becomes_a_map_with_every_part_drawn() {
        let mut ui = map_of(LIST).unwrap();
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
        let (rows, map) = store_of(LIST).unwrap();
        let rows: Vec<Value> = rows.lines().map(|l| serde_json::from_str(l).unwrap()).collect();
        assert_eq!(rows.len(), LIST.lines().count() - 1, "the name is no row");
        let drawn = map_of(LIST).unwrap();
        for r in &rows {
            let id = r["id"].as_str().unwrap();
            let seated = ["a", "b", "c"].contains(&id);
            assert_eq!(r["at"], if seated { json!(drawn.eff_at(id).unwrap()) } else { Value::Null }, "{id}");
        }
        assert_eq!((&rows[1]["label"], &rows[1]["shape"], &rows[0]["box"]), (&json!("A"), &json!("round"), &json!(true)));
        let map: MapConfig = serde_json::from_str(&map).unwrap();
        assert_eq!((map.name.as_str(), map.view.as_str()), ("m", "map"));
        assert!(open(&["../x".into()]).is_err() && open(&[]).is_err());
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
        let mut ui = map_of(&list).unwrap();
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
