//! The hub the window needs: joined if one serves this map, started if not, and
//! ended with the window. So every way of starting the window is the whole app.

use std::hash::{DefaultHasher, Hash, Hasher};
use std::os::unix::net::UnixStream;
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::Mutex;
use std::time::{Duration, Instant};

/// How long a hub may take to start (from a checkout it may compile first).
const WAIT: Duration = Duration::from_secs(20);

/// The hub this window started, if it did.
static OWN: Mutex<Option<Child>> = Mutex::new(None);

/// What tells one map's socket, window and table from another's: empty for the
/// default map, else `-<hash>` of the files `$FLAGMAN_NODES` / `$FLAGMAN_MAP`.
pub fn map_key() -> String {
    key_of(absolute("FLAGMAN_NODES"), absolute("FLAGMAN_MAP"))
}

fn key_of(nodes: Option<PathBuf>, map: Option<PathBuf>) -> String {
    if nodes.is_none() && map.is_none() {
        return String::new();
    }
    let mut h = DefaultHasher::new();
    (nodes, map).hash(&mut h);
    format!("-{:016x}", h.finish())
}

fn absolute(var: &str) -> Option<PathBuf> {
    std::path::absolute(std::env::var_os(var)?).ok()
}

pub fn socket_path(key: &str) -> PathBuf {
    let dir = std::env::var_os("XDG_RUNTIME_DIR").map_or_else(std::env::temp_dir, PathBuf::from);
    dir.join(format!("flagman{key}.sock"))
}

/// A connection to the hub at `path`; starts one if none answers.
pub fn connect(path: &str) -> Result<UnixStream, String> {
    if let Ok(s) = UnixStream::connect(path) {
        return Ok(s);
    }
    let mut child = command()?
        .env("FLAGMAN_HUB", path)
        .stdin(Stdio::null())
        .spawn()
        .map_err(|e| format!("could not start it: {e}"))?;
    let begun = Instant::now();
    loop {
        if let Ok(s) = UnixStream::connect(path) {
            *OWN.lock().unwrap() = Some(child);
            return Ok(s);
        }
        if let Ok(Some(status)) = child.try_wait() {
            return Err(format!("it ended at once: {status}"));
        }
        if begun.elapsed() > WAIT {
            end(&mut child);
            return Err("it did not answer".into());
        }
        std::thread::sleep(Duration::from_millis(50));
    }
}

/// How the hub is run: `$FLAGMAN_HUB_BIN` (the installed app sets it), else from
/// the checkout this was built in, else `flagman-hub`.
fn command() -> Result<Command, String> {
    let checkout = Path::new(env!("CARGO_MANIFEST_DIR")).join("../hub");
    let mut c = if let Some(bin) = std::env::var_os("FLAGMAN_HUB_BIN") {
        Command::new(bin)
    } else if checkout.join("mix.exs").exists() {
        let mut c = Command::new("mix");
        c.args(["run", "--no-halt"]).current_dir(checkout);
        c
    } else {
        Command::new("flagman-hub")
    };
    // it may run elsewhere: a relative path would mean another file there
    for var in ["FLAGMAN_NODES", "FLAGMAN_MAP"] {
        if let Some(p) = absolute(var) {
            c.env(var, p);
        }
    }
    // end it even if the window is killed
    // SAFETY: prctl is a plain system call, safe between fork and exec
    unsafe {
        c.pre_exec(|| {
            libc::prctl(libc::PR_SET_PDEATHSIG, libc::SIGTERM);
            Ok(())
        });
    }
    Ok(c)
}

/// End the hub this window started.
pub fn stop() {
    if let Some(mut child) = OWN.lock().unwrap().take() {
        end(&mut child);
    }
}

/// Erlang drops a TERM that comes while it is starting: send it until it takes.
fn end(child: &mut Child) {
    for _ in 0..30 {
        if matches!(child.try_wait(), Ok(Some(_)) | Err(_)) {
            return;
        }
        // SAFETY: our own child, not yet waited for, so the pid is still its
        unsafe { libc::kill(child.id() as i32, libc::SIGTERM) };
        std::thread::sleep(Duration::from_millis(100));
    }
    let _ = child.kill();
    let _ = child.wait();
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn each_map_has_its_own_key_and_the_default_none() {
        let p = |s: &str| Some(PathBuf::from(s));
        assert_eq!(key_of(None, None), "");
        assert_ne!(key_of(p("/a"), None), key_of(p("/b"), None));
        assert_ne!(key_of(p("/a"), None), key_of(None, p("/a")));
        assert_eq!(key_of(p("/a"), p("/b")), key_of(p("/a"), p("/b")));
        assert!(socket_path("").ends_with("flagman.sock"));
    }
}
