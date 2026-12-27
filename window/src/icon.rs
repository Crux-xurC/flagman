//! The pictures of `icon`: SVG files that a person had imported, kept by name in
//! `$XDG_DATA_HOME/flagman/icons/<name>.svg` (docs/ptopmap.md#uid). A picture is a
//! shape: it is drawn in one colour, whatever its own are.

use std::cell::RefCell;
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::rc::Rc;
use std::time::SystemTime;

use gtk::cairo::{Context, Format, ImageSurface};
use gtk::glib;

/// As wide and as high as it is drawn, in a node and in the dictionary.
pub const SIZE: f64 = 20.0;
/// A picture for a node is no larger a file than this.
const MOST: usize = 1 << 20;

/// What is used of librsvg. It loads nothing that a file refers to outside itself.
mod rsvg {
    use gtk::{cairo::ffi::cairo_t, glib::ffi::GError};

    #[repr(C)]
    pub struct Rectangle {
        pub x: f64,
        pub y: f64,
        pub width: f64,
        pub height: f64,
    }
    pub enum Handle {}

    #[link(name = "rsvg-2")]
    unsafe extern "C" {
        pub fn rsvg_handle_new_from_data(data: *const u8, len: usize, error: *mut *mut GError) -> *mut Handle;
        pub fn rsvg_handle_render_document(h: *mut Handle, cr: *mut cairo_t, r: *const Rectangle, error: *mut *mut GError) -> i32;
    }
}

pub struct Picture(*mut rsvg::Handle);

impl Drop for Picture {
    fn drop(&mut self) {
        // SAFETY: a GObject that `read` was given, and this its one owner
        unsafe { glib::gobject_ffi::g_object_unref(self.0.cast()) }
    }
}

/// What an error says, and that is the end of it.
fn told(error: *mut glib::ffi::GError) -> String {
    if error.is_null() {
        return "it cannot be read as an SVG".into();
    }
    // SAFETY: a GError that librsvg gave us to free
    let error: glib::Error = unsafe { glib::translate::from_glib_full(error) };
    error.message().split_whitespace().collect::<Vec<_>>().join(" ")
}

impl Picture {
    pub fn read(svg: &[u8]) -> Result<Picture, String> {
        let mut error = std::ptr::null_mut();
        // SAFETY: the bytes are only read, during the call
        let handle = unsafe { rsvg::rsvg_handle_new_from_data(svg.as_ptr(), svg.len(), &mut error) };
        if handle.is_null() { Err(told(error)) } else { Ok(Picture(handle)) }
    }

    /// Lay its shape in a square of `size` about the point, in the pen's colour as it is set.
    pub fn draw(&self, cr: &Context, (x, y): (f64, f64), size: f64) -> Result<(), String> {
        let at = rsvg::Rectangle { x: x - size / 2.0, y: y - size / 2.0, width: size, height: size };
        let mut error = std::ptr::null_mut();
        cr.push_group();
        // SAFETY: both live through the call
        let done = unsafe { rsvg::rsvg_handle_render_document(self.0, cr.to_raw_none(), &at, &mut error) };
        let shape = cr.pop_group().map_err(|e| e.to_string())?;
        if done == 0 {
            return Err(told(error));
        }
        cr.mask(&shape).map_err(|e| e.to_string())
    }

    /// How much of its square it covers, from none to all.
    fn covers(&self) -> Result<f64, String> {
        let side = 48;
        let mut surface = ImageSurface::create(Format::A8, side, side).map_err(|e| e.to_string())?;
        {
            let cr = Context::new(&surface).map_err(|e| e.to_string())?;
            let half = side as f64 / 2.0;
            self.draw(&cr, (half, half), side as f64)?;
        }
        let data = surface.data().map_err(|e| e.to_string())?;
        Ok(data.iter().map(|v| *v as f64).sum::<f64>() / 255.0 / (side * side) as f64)
    }
}

pub fn store() -> PathBuf {
    crate::data_dir().join("icons")
}

/// The file of a name typed in the table, if it can be one of ours.
fn file(name: &str, store: &Path) -> Option<PathBuf> {
    let plain = !name.is_empty() && !name.starts_with('.') && !name.contains(['/', '\0']);
    plain.then(|| store.join(format!("{name}.svg")))
}

/// The picture of that name; read again when its file has changed.
pub fn picture(name: &str) -> Option<Rc<Picture>> {
    type Read = (SystemTime, Option<Rc<Picture>>);
    thread_local!(static READ: RefCell<HashMap<PathBuf, Read>> = RefCell::default());
    let file = file(name, &store())?;
    let made = std::fs::metadata(&file).ok()?.modified().ok()?;
    READ.with_borrow_mut(|read| {
        if read.get(&file).is_none_or(|(then, _)| *then != made) {
            let picture = std::fs::read(&file).ok().and_then(|svg| Picture::read(&svg).ok()).map(Rc::new);
            read.insert(file.clone(), (made, picture));
        }
        read[&file].1.clone()
    })
}

/// Is it a file for this, and not a diagram?
pub fn is_one(path: &Path) -> bool {
    path.extension().is_some_and(|e| e.eq_ignore_ascii_case("svg"))
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Kept {
    New,
    Same,
    Replaced,
}

/// Keep a copy under the file's name. Another picture that has the name stays, unless
/// it is to be replaced: maps may use it.
pub fn keep(source: &Path, store: &Path, replace: bool) -> Result<(PathBuf, Kept), String> {
    let text = |e: std::io::Error| e.to_string();
    let name = source.file_stem().and_then(|n| n.to_str()).map(str::trim).unwrap_or_default();
    let to = file(name, store).ok_or("its name cannot be a word in the table")?;
    if std::fs::metadata(source).map_err(text)?.len() > MOST as u64 {
        return Err("it is larger than 1 MiB".into());
    }
    let svg = std::fs::read(source).map_err(text)?;
    match Picture::read(&svg)?.covers()? {
        c if c < 0.001 => return Err("nothing is seen in it".into()),
        c if c > 0.98 => eprintln!("flagman: {}: it has a background, and will be a filled square", source.display()),
        _ => {}
    }
    let kept = match std::fs::read(&to) {
        Ok(old) if old == svg => return Ok((to, Kept::Same)),
        Ok(_) if !replace => return Err(format!("another icon is named {name} (--replace puts this one in its place)")),
        Ok(_) => Kept::Replaced,
        Err(_) => Kept::New,
    };
    std::fs::create_dir_all(store).map_err(text)?;
    // whole or not at all: the window may be reading it
    let aside = store.join(format!(".new-{}", std::process::id()));
    std::fs::write(&aside, svg).and_then(|()| std::fs::rename(&aside, &to)).map_err(text)?;
    Ok((to, kept))
}

/// Every SVG in a folder (not in those within it), and what became of them in a line.
pub fn keep_all(folder: &Path, store: &Path, replace: bool) -> Result<(String, bool), String> {
    let files = std::fs::read_dir(folder).map_err(|e| e.to_string())?;
    let mut files: Vec<PathBuf> = files.flatten().map(|f| f.path()).filter(|p| is_one(p) && p.is_file()).collect();
    if files.is_empty() {
        return Err("there is no .svg in this folder".into());
    }
    files.sort();
    let (mut new, mut same, mut replaced, mut not) = (0, 0, 0, 0);
    for f in &files {
        match keep(f, store, replace) {
            Ok((_, Kept::New)) => new += 1,
            Ok((_, Kept::Same)) => same += 1,
            Ok((_, Kept::Replaced)) => replaced += 1,
            Err(e) => {
                eprintln!("flagman: {}: {e}", f.display());
                not += 1;
            }
        }
    }
    let said = format!("{}: {new} new, {same} there already, {replaced} replaced, {not} not imported", store.display());
    Ok((said, not == 0))
}

#[cfg(test)]
mod tests {
    use super::*;

    const DISC: &str = r##"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24"><circle cx="12" cy="12" r="10" fill="#ff0000"/></svg>"##;
    // as lucide's are: lines, in the colour of the text
    const LINE: &str = r#"<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><path d="M4 12h16"/></svg>"#;

    #[test]
    fn a_picture_is_drawn_in_the_pens_colour() {
        for (svg, least, most) in [(DISC, 0.5, 0.6), (LINE, 0.04, 0.07)] {
            let c = Picture::read(svg.as_bytes()).unwrap().covers().unwrap();
            assert!(c > least && c < most, "{c}");
        }
        let mut surface = ImageSurface::create(Format::ARgb32, 40, 40).unwrap();
        {
            let cr = Context::new(&surface).unwrap();
            cr.set_source_rgb(0.0, 1.0, 0.0);
            Picture::read(DISC.as_bytes()).unwrap().draw(&cr, (20.0, 20.0), SIZE).unwrap();
        }
        let stride = surface.stride() as usize;
        let data = surface.data().unwrap();
        let at = |x: usize, y: usize| u32::from_ne_bytes(data[y * stride + 4 * x..][..4].try_into().unwrap());
        assert_eq!((at(20, 20), at(20, 5), at(5, 20)), (0xff00ff00, 0, 0));
    }

    #[test]
    fn an_icon_is_kept_by_its_name_and_not_lost_to_another() {
        let dir = std::env::temp_dir().join(format!("flagman-icons-{}", std::process::id()));
        let (from, store) = (dir.join("from"), dir.join("icons"));
        std::fs::create_dir_all(&from).unwrap();
        let put = |name: &str, svg: &str| {
            std::fs::write(from.join(name), svg).unwrap();
            from.join(name)
        };
        let one = put("図.svg", DISC);
        assert_eq!(keep(&one, &store, false).unwrap(), (store.join("図.svg"), Kept::New));
        assert_eq!(keep(&one, &store, false).unwrap().1, Kept::Same);
        put("図.svg", LINE);
        assert!(keep(&one, &store, false).unwrap_err().contains("--replace"));
        assert_eq!(std::fs::read_to_string(store.join("図.svg")).unwrap(), DISC);
        assert_eq!(keep(&one, &store, true).unwrap().1, Kept::Replaced);
        // what is no picture is not kept, and the others of the folder are
        put("broken.svg", "<svg");
        put("empty.svg", r#"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24"/>"#);
        put("line.SVG", LINE);
        put("notes.txt", "no");
        let (said, all) = keep_all(&from, &store, false).unwrap();
        assert!(said.ends_with("1 new, 1 there already, 0 replaced, 2 not imported") && !all, "{said}");
        let mut there: Vec<_> = std::fs::read_dir(&store).unwrap().map(|f| f.unwrap().file_name()).collect();
        there.sort();
        assert_eq!(there, ["line.svg", "図.svg"]);
        assert!(keep_all(&store.join("none"), &store, false).is_err());
        // a name in the table does not lead out of the store
        assert!(file("../x", &store).is_none() && file("", &store).is_none() && file(".x", &store).is_none());
        std::fs::remove_dir_all(dir).unwrap();
    }
}
