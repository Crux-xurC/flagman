//! `flagman import FILE…`: a diagram file, drawn as an SVG (docs/ptopmap.md#d-import).
//!
//! The file is copied, the copy is turned into the object list by `flag-import`,
//! and the list is laid out and drawn. All of it is kept together, in
//! `$XDG_DATA_HOME/flagman/imports/<name>/`; the file itself is only read. No
//! window, no hub and no display are needed.

use std::path::{Path, PathBuf};
use std::process::Command;

use serde_json::{json, Value};

use crate::{render_svg, HubDef, Page, Ui};

/// Import each file, saying where its SVG is. False if one could not be read.
pub fn run(files: &[String]) -> bool {
    if files.is_empty() {
        eprintln!("usage: flagman import FILE...   (mermaid flowcharts; each is drawn as an SVG)");
        return false;
    }
    let store = crate::data_dir().join("imports");
    let mut all = true;
    for file in files {
        match import(Path::new(file), &store) {
            Ok(svg) => println!("{}", svg.display()),
            Err(e) => {
                eprintln!("flagman: {file}: {e}");
                all = false;
            }
        }
    }
    all
}

fn import(file: &Path, store: &Path) -> Result<PathBuf, String> {
    let source = file.canonicalize().map_err(|e| e.to_string())?;
    let name = source.file_stem().ok_or("it has no name")?.to_string_lossy().into_owned();
    let home = home_of(&source, &name, store);

    // made aside and then put in place, so a file with a mistake in it leaves the
    // last good import as it was
    let new = store.join(format!(".new-{}", std::process::id()));
    let made = make(&source, &name, &new).and_then(|()| put(&new, &home).map_err(|e| e.to_string()));
    let _ = std::fs::remove_dir_all(&new);
    made.map(|()| home.join(format!("{name}.svg")))
}

/// Everything of one import, in the folder `new`.
fn make(source: &Path, name: &str, new: &Path) -> Result<(), String> {
    let text = |e: std::io::Error| e.to_string();
    std::fs::create_dir_all(new).map_err(text)?;
    let copy = new.join(source.file_name().unwrap_or_default());
    std::fs::write(&copy, std::fs::read(source).map_err(text)?).map_err(text)?;
    std::fs::write(new.join(SOURCE), source.as_os_str().as_encoded_bytes()).map_err(text)?;

    let out = Command::new("flag-import")
        .arg("list")
        .arg(&copy)
        .output()
        .map_err(|e| format!("flag-import could not be run: {e}"))?;
    let said = String::from_utf8_lossy(&out.stderr);
    let said: Vec<&str> = said.lines().map(|l| l.trim_start_matches("flag-import: ")).collect();
    if !out.status.success() {
        return Err(format!("not imported\n  {}", said.join("\n  ")));
    }
    for note in said {
        eprintln!("flagman: {}: {note}", source.display());
    }
    let list = String::from_utf8_lossy(&out.stdout);
    std::fs::write(new.join(format!("{name}.list.jsonl")), list.as_bytes()).map_err(text)?;

    let mut ui = map_of(&list)?;
    if !ui.fit_all() {
        eprintln!("flagman: {}: some texts cover others", source.display());
    }
    render_svg(&mut ui, &new.join(format!("{name}.svg")), Page::Tight)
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
    let (mut name, mut nodes, mut arcs) = (json!("map"), Vec::new(), Vec::new());
    for line in list.lines() {
        let o: Value = serde_json::from_str(line).map_err(|e| e.to_string())?;
        match o["kind"].as_str() {
            Some("map") => name = o["name"].clone(),
            Some("node" | "box") => nodes.push(o),
            Some("arc") => arcs.push(o),
            _ => return Err(format!("an unknown kind of object: {line}")),
        }
    }
    let def = json!({ "name": name, "lattice": "grid", "cell": [64, 64], "nodes": nodes, "arcs": arcs });
    let def: HubDef = serde_json::from_value(def).map_err(|e| e.to_string())?;
    let font = std::env::var("FLAGMAN_FONT").unwrap_or_else(|_| crate::FONT.to_string());
    let mut ui = Ui::new(def.cfg, def.nodes, font, None);
    for (id, at) in ui.by_boxes() {
        ui.set_at(&id, at);
    }
    ui.recompute_layout();
    Ok(ui)
}

#[cfg(test)]
mod tests {
    use super::*;

    const LIST: &str = r#"{"kind":"map","name":"m"}
{"kind":"box","id":"p","label":"Outer","line":1}
{"kind":"node","id":"a","label":"A","shape":"round","within":"p","line":2}
{"kind":"box","id":"q","label":"Inner","within":"p","line":3}
{"kind":"node","id":"b","within":"q","line":4}
{"kind":"node","id":"c","line":5}
{"kind":"arc","from":"a","to":"b","label":"text","dash":true,"both":true,"line":6}
{"kind":"arc","from":"c","to":"c","thick":true,"line":7}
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
    fn arc_texts_are_given_room() {
        let mut list = String::new();
        for i in 0..5 {
            list += &format!("{{\"kind\":\"node\",\"id\":\"n{i}\",\"label\":\"node {i}\"}}\n");
        }
        for (a, b) in (0..5).flat_map(|a| (0..5).map(move |b| (a, b))).filter(|(a, b)| a != b) {
            list += &format!("{{\"kind\":\"arc\",\"from\":\"n{a}\",\"to\":\"n{b}\",\"label\":\"from {a} to {b}\"}}\n");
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
