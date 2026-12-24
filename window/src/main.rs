//! flagman window — skeleton (option A, one GTK4 window).
//!
//! The five panes of docs/ui.md laid out by the skin's split tree:
//!
//!   outer (h, 3:2) = [ left | right ]
//!     left  (v, 3:2) = [ map | bottom ]
//!       bottom (h, 2:1) = [ table | dictionary ]
//!     right (v, 1:4) = [ command | palette ]
//!
//! Each pane is a placeholder (a tag with its name, coord and kind) for now;
//! the hub-defined content — SVG map, VisiData, dictionary, commandlet,
//! palette — is wired later. Splits are gtk::Paned, so the dividers drag.

use gtk::prelude::*;
use gtk::{
    glib, Application, ApplicationWindow, Box as GtkBox, CssProvider, Label, Orientation, Paned,
};

const APP_ID: &str = "org.flagman.Window";

const CSS: &str = "
window            { background-color: #0a100d; }
.pane             { background-color: #0e1512; border: 1px solid #1f362b;
                    border-radius: 10px; margin: 3px; }
.tag              { padding: 6px 10px; background-color: #0c120f;
                    border-bottom: 1px solid #1f362b; }
.body             { background-color: #0a0f0d; }
paned > separator { background-color: #16241d; min-width: 3px; min-height: 3px; }
";

fn main() -> glib::ExitCode {
    let app = Application::builder().application_id(APP_ID).build();
    app.connect_startup(|_| load_css());
    app.connect_activate(build_ui);
    app.run()
}

fn load_css() {
    let provider = CssProvider::new();
    provider.load_from_string(CSS);
    if let Some(display) = gtk::gdk::Display::default() {
        gtk::style_context_add_provider_for_display(
            &display,
            &provider,
            gtk::STYLE_PROVIDER_PRIORITY_APPLICATION,
        );
    }
}

/// A placeholder pane: a tag (name · coord · kind) over an empty body.
fn pane(name: &str, coord: &str, kind: &str) -> GtkBox {
    let b = GtkBox::new(Orientation::Vertical, 0);
    b.add_css_class("pane");
    b.set_hexpand(true);
    b.set_vexpand(true);

    let tag = Label::new(None);
    tag.add_css_class("tag");
    tag.set_xalign(0.0);
    tag.set_markup(&format!(
        "<span foreground='#57d98b' weight='bold'>{name}</span>  \
         <span foreground='#e3b24a'>{coord}</span>   \
         <span foreground='#6f8f80' size='small'>{kind}</span>"
    ));
    b.append(&tag);

    let body = GtkBox::new(Orientation::Vertical, 0);
    body.add_css_class("body");
    body.set_hexpand(true);
    body.set_vexpand(true);
    b.append(&body);
    b
}

/// A split of two children with a given initial divider position; children
/// resize with the pane and do not collapse past their content.
fn split(orientation: Orientation, start: &impl IsA<gtk::Widget>, end: &impl IsA<gtk::Widget>, position: i32) -> Paned {
    let p = Paned::new(orientation);
    p.set_start_child(Some(start));
    p.set_end_child(Some(end));
    p.set_resize_start_child(true);
    p.set_resize_end_child(true);
    p.set_shrink_start_child(false);
    p.set_shrink_end_child(false);
    p.set_position(position);
    p
}

fn build_ui(app: &Application) {
    let map = pane("map", "1.1.1", "declarative · SVG + grid");
    let table = pane("table", "1.2.1", "terminal · VisiData / tmux");
    let dictionary = pane("dictionary", "1.2.2", "declarative");
    let command = pane("command", "2.1.1", "declarative · commandlet");
    let palette = pane("palette", "2.2.1", "declarative · dialogue swaps in");

    // Initial divider positions are default-size fractions of the skin ratios;
    // they are only a starting point — the dividers drag.
    let bottom = split(Orientation::Horizontal, &table, &dictionary, 500); // table 2 : dict 1
    let left = split(Orientation::Vertical, &map, &bottom, 470); // map 3 : bottom 2
    let right = split(Orientation::Vertical, &command, &palette, 150); // command 1 : palette 4
    let outer = split(Orientation::Horizontal, &left, &right, 760); // left 3 : right 2

    let window = ApplicationWindow::builder()
        .application(app)
        .title("flagman")
        .default_width(1280)
        .default_height(820)
        .child(&outer)
        .build();

    window.present();
}
