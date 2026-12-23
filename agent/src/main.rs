//! deskd: one pty per window on the page, all sharing one virtio console.

mod apps;
mod frame;

use apps::App;
use frame::*;
use std::{
    collections::BTreeMap,
    ffi::CString,
    fs, io, mem,
    path::Path,
    process::exit,
    ptr,
    time::{Duration, Instant},
};

const USER: &str = "sreehari";
const APPS_DIR: &str = "/etc/applications";
/// Programs ask the page for things here, one `verb \t argument \t ...` line at a time.
const DESKTOP: &str = "/run/desktop";
const LONGEST_ASK: usize = 1024;
/// How much may wait for the wire before programs have to pause.
const BACKLOG: usize = 16 * 1024;
/// How far a program may run ahead of what the page has drawn. Without a limit, Ctrl+C on
/// `yes` would only show after everything already printed.
const UNDRAWN: u32 = 64 * 1024;
/// How long after something happens to look at which programs are in front. Long enough
/// that `ls` doesn't flash up as a title.
const LOOK_AFTER: Duration = Duration::from_millis(150);

struct Session {
    pid: libc::pid_t,
    master: i32,
    /// Typed on the page, not yet taken by the program's terminal
    input: Vec<u8>,
    accepted: u32,
    /// Running totals: bytes sent to the page, and bytes it says it has drawn
    sent: u32,
    drawn: u32,
    exited: Option<u8>,
    title: String,
}

impl Session {
    fn may_print(&self) -> bool {
        self.sent.wrapping_sub(self.drawn) < UNDRAWN
    }
}

/// The program a terminal's keys go to, or empty while that's just the shell.
/// None: can't tell, for example because the first program of a pipeline has finished.
fn in_front(master: i32) -> Option<String> {
    let group = unsafe { libc::tcgetpgrp(master) };
    let comm = fs::read(format!("/proc/{group}/comm")).ok()?;
    let name = String::from_utf8_lossy(&comm).trim().replace(char::is_control, " ");
    // Before a program starts, its process is still a copy of us or of the shell
    Some(if name == "sh" || name == "deskd" { String::new() } else { name })
}

fn stats() -> String {
    let read = |p: &str| fs::read_to_string(p).unwrap_or_default();
    let mem = read("/proc/meminfo");
    let kb = |key: &str| mem.lines().find_map(|l| l.strip_prefix(key)?.split_whitespace().next()).unwrap_or("0").to_owned();
    let uptime = read("/proc/uptime");
    let load = read("/proc/loadavg");
    [
        read("/proc/sys/kernel/osrelease").trim(),
        uptime.split('.').next().unwrap_or("0"),
        &kb("MemTotal:"),
        &kb("MemAvailable:"),
        load.split('/').nth(1).and_then(|s| s.split(' ').next()).unwrap_or("0"),
    ]
    .join("\t")
}

fn check(what: &str, r: i32) -> i32 {
    if r < 0 {
        eprintln!("deskd: {what}: {}", io::Error::last_os_error());
        exit(1);
    }
    r
}

fn cstr(s: &str) -> CString {
    CString::new(s.replace('\0', "")).unwrap()
}

/// None: nothing to read just now. Some(0): the other end is gone.
fn read(fd: i32, buf: &mut [u8]) -> Option<usize> {
    let n = unsafe { libc::read(fd, buf.as_mut_ptr().cast(), buf.len()) };
    if n >= 0 {
        return Some(n as usize);
    }
    match io::Error::last_os_error().raw_os_error() {
        Some(libc::EAGAIN) | Some(libc::EINTR) => None,
        _ => Some(0),
    }
}

/// Writes what fits and removes it from `buf`.
fn flush(fd: i32, buf: &mut Vec<u8>) -> usize {
    if buf.is_empty() {
        return 0;
    }
    let n = unsafe { libc::write(fd, buf.as_ptr().cast(), buf.len()) }.max(0) as usize;
    buf.drain(..n);
    n
}

fn nonblocking(fd: i32) {
    unsafe { libc::fcntl(fd, libc::F_SETFL, libc::fcntl(fd, libc::F_GETFL) | libc::O_NONBLOCK) };
}

fn open_wire(path: &str) -> i32 {
    let fd = unsafe { libc::open(cstr(path).as_ptr(), libc::O_RDWR | libc::O_NOCTTY | libc::O_NONBLOCK | libc::O_CLOEXEC) };
    check(path, fd);
    unsafe {
        let mut t: libc::termios = mem::zeroed();
        check("tcgetattr", libc::tcgetattr(fd, &mut t));
        libc::cfmakeraw(&mut t);
        check("tcsetattr", libc::tcsetattr(fd, libc::TCSANOW, &t));
    }
    fd
}

fn open_window(cols: u16, rows: u16, app: Option<&App>) -> Option<Session> {
    // Everything that allocates happens before the fork
    let user = cstr(USER);
    let pw = unsafe { libc::getpwnam(user.as_ptr()) };
    if pw.is_null() {
        eprintln!("deskd: no user {USER}");
        return None;
    }
    let (uid, gid, home) = unsafe { ((*pw).pw_uid, (*pw).pw_gid, (*pw).pw_dir) };
    let home = unsafe { std::ffi::CStr::from_ptr(home) }.to_owned();

    // A login shell either way, so apps get the same environment as a prompt does
    let mut argv = vec![cstr("-sh")];
    if let Some(app) = app {
        argv.extend([cstr("-c"), cstr(&format!("exec {}", app.exec))]);
    }
    let mut env = vec![
        cstr(&format!("HOME={}", home.to_string_lossy())),
        cstr(&format!("USER={USER}")),
        cstr(&format!("LOGNAME={USER}")),
        cstr("SHELL=/bin/sh"),
        cstr("TERM=xterm-256color"),
        cstr("COLORTERM=truecolor"),
        cstr("PATH=/usr/local/bin:/bin:/sbin:/usr/bin:/usr/sbin"),
    ];
    // The page passes the visitor's time zone on the kernel command line, and init hands it on
    env.extend(std::env::var("TZ").ok().map(|tz| cstr(&format!("TZ={tz}"))));
    let pointers = |v: &[CString]| v.iter().map(|c| c.as_ptr()).chain([ptr::null()]).collect::<Vec<_>>();
    let (argv_p, env_p) = (pointers(&argv), pointers(&env));

    let size = libc::winsize { ws_row: rows, ws_col: cols, ws_xpixel: 0, ws_ypixel: 0 };
    let mut master = -1;
    let pid = unsafe { libc::forkpty(&mut master, ptr::null_mut(), ptr::null(), &size) };
    if pid < 0 {
        eprintln!("deskd: forkpty: {}", io::Error::last_os_error());
        return None;
    }
    if pid == 0 {
        unsafe {
            let mut none: libc::sigset_t = mem::zeroed();
            libc::sigemptyset(&mut none);
            libc::sigprocmask(libc::SIG_SETMASK, &none, ptr::null_mut());
            libc::signal(libc::SIGPIPE, libc::SIG_DFL);
            let switched = libc::getuid() == uid
                || (libc::initgroups(user.as_ptr(), gid) == 0 && libc::setgid(gid) == 0 && libc::setuid(uid) == 0);
            if !switched {
                libc::_exit(126);
            }
            libc::chdir(home.as_ptr());
            libc::execve(c"/bin/sh".as_ptr(), argv_p.as_ptr(), env_p.as_ptr());
            libc::_exit(127);
        }
    }
    nonblocking(master);
    unsafe { libc::fcntl(master, libc::F_SETFD, libc::FD_CLOEXEC) };
    Some(Session { pid, master, input: Vec::new(), accepted: 0, sent: 0, drawn: 0, exited: None, title: String::new() })
}

struct Desk {
    apps: Vec<App>,
    sessions: BTreeMap<u8, Session>,
    out: Vec<u8>,
}

impl Desk {
    fn handle(&mut self, f: Frame) {
        match f.kind {
            OPEN if f.channel != 0 && !self.sessions.contains_key(&f.channel) => {
                let id = String::from_utf8_lossy(f.payload.get(4..).unwrap_or_default()).into_owned();
                let app = self.apps.iter().find(|a| a.id == id);
                let opened = match (size(&f.payload), id.is_empty() || app.is_some()) {
                    (Some((cols, rows)), true) => open_window(cols, rows, app),
                    _ => None,
                };
                match opened {
                    Some(s) => drop(self.sessions.insert(f.channel, s)),
                    None => encode(&mut self.out, f.channel, EXIT, &[127]),
                }
            }
            DATA => {
                if let Some(s) = self.sessions.get_mut(&f.channel) {
                    s.input.extend_from_slice(&f.payload);
                }
            }
            ACK => {
                if let (Some(s), Ok(total)) = (self.sessions.get_mut(&f.channel), f.payload.as_slice().try_into()) {
                    s.drawn = u32::from_le_bytes(total);
                }
            }
            RESIZE => {
                if let (Some(s), Some((cols, rows))) = (self.sessions.get(&f.channel), size(&f.payload)) {
                    let ws = libc::winsize { ws_row: rows, ws_col: cols, ws_xpixel: 0, ws_ypixel: 0 };
                    unsafe { libc::ioctl(s.master, libc::TIOCSWINSZ as _, &ws) };
                }
            }
            CLOSE => {
                if let Some(s) = self.sessions.remove(&f.channel) {
                    // Closing the master hangs up the terminal, as closing a real window would
                    unsafe { libc::close(s.master) };
                }
            }
            ASK_STATS => encode(&mut self.out, 0, STATS, stats().as_bytes()),
            _ => {}
        }
    }

    /// Passes on every whole line in `asks` and leaves the rest for later.
    fn ask(&mut self, asks: &mut Vec<u8>) {
        while let Some(end) = asks.iter().position(|&b| b == b'\n') {
            let line: Vec<u8> = asks.drain(..=end).take(end).collect();
            match line.as_slice() {
                b"" => {}
                b"poweroff" => encode(&mut self.out, 0, HALT, &[]),
                _ if line.len() <= LONGEST_ASK => encode(&mut self.out, 0, ASK, &line),
                _ => {}
            }
        }
        // Someone is pouring in a file. Drop it rather than keep it
        if asks.len() > LONGEST_ASK * 4 {
            asks.clear();
        }
    }

    fn name_windows(&mut self) {
        for (&ch, s) in &mut self.sessions {
            let Some(name) = in_front(s.master) else { continue };
            let title = self.apps.iter().find(|a| a.command() == name).map_or(name, |a| a.name.clone());
            if title != s.title {
                encode(&mut self.out, ch, TITLE, title.as_bytes());
                s.title = title;
            }
        }
    }

    fn reap(&mut self) {
        let mut status = 0;
        loop {
            let pid = unsafe { libc::waitpid(-1, &mut status, libc::WNOHANG) };
            if pid <= 0 {
                return;
            }
            let code = if libc::WIFEXITED(status) { libc::WEXITSTATUS(status) as u8 } else { 128 + libc::WTERMSIG(status) as u8 };
            if let Some(s) = self.sessions.values_mut().find(|s| s.pid == pid) {
                s.exited = Some(code);
            }
        }
    }

    /// Moves bytes both ways for every window.
    fn pump(&mut self) {
        let mut buf = [0u8; 4096];
        let mut done = Vec::new();
        for (&ch, s) in &mut self.sessions {
            let n = flush(s.master, &mut s.input);
            if n > 0 {
                s.accepted = s.accepted.wrapping_add(n as u32);
                encode(&mut self.out, ch, ACK, &s.accepted.to_le_bytes());
            }
            if self.out.len() >= BACKLOG || !s.may_print() {
                continue;
            }
            match read(s.master, &mut buf) {
                Some(n) if n > 0 => {
                    s.sent = s.sent.wrapping_add(n as u32);
                    encode(&mut self.out, ch, DATA, &buf[..n]);
                }
                // Only leave once everything it printed has gone out
                _ => {
                    if let Some(code) = s.exited {
                        done.push((ch, code));
                    }
                }
            }
        }
        for (ch, code) in done {
            let s = self.sessions.remove(&ch).unwrap();
            unsafe { libc::close(s.master) };
            encode(&mut self.out, ch, EXIT, &[code]);
        }
    }
}

fn main() {
    let path = std::env::args().nth(1).unwrap_or_else(|| "/dev/hvc1".into());
    let wire = open_wire(&path);

    let children = unsafe {
        let mut set: libc::sigset_t = mem::zeroed();
        libc::sigemptyset(&mut set);
        libc::sigaddset(&mut set, libc::SIGCHLD);
        libc::sigprocmask(libc::SIG_BLOCK, &set, ptr::null_mut());
        check("signalfd", libc::signalfd(-1, &set, libc::SFD_NONBLOCK | libc::SFD_CLOEXEC))
    };

    // Open to anyone. The page decides which verbs it knows, and none can do harm
    let fifo = unsafe {
        let p = cstr(DESKTOP);
        libc::mkfifo(p.as_ptr(), 0o622);
        libc::chmod(p.as_ptr(), 0o622);
        check(DESKTOP, libc::open(p.as_ptr(), libc::O_RDWR | libc::O_NONBLOCK | libc::O_CLOEXEC))
    };

    let mut desk = Desk { apps: apps::load(Path::new(APPS_DIR)), sessions: BTreeMap::new(), out: Vec::new() };
    encode(&mut desk.out, 0, HELLO, &[VERSION]);
    encode(&mut desk.out, 0, APPS, apps::listing(&desk.apps).as_bytes());

    let mut decoder = Decoder::default();
    let mut taken = 0u32;
    let mut buf = [0u8; 4096];
    let mut asks = Vec::new();
    let mut look: Option<Instant> = None;
    loop {
        flush(wire, &mut desk.out);

        let room = desk.out.len() < BACKLOG;
        let mut fds = vec![
            libc::pollfd { fd: wire, events: libc::POLLIN | if desk.out.is_empty() { 0 } else { libc::POLLOUT }, revents: 0 },
            libc::pollfd { fd: children, events: libc::POLLIN, revents: 0 },
            libc::pollfd { fd: fifo, events: if room { libc::POLLIN } else { 0 }, revents: 0 },
        ];
        let mut leaving = false;
        for s in desk.sessions.values() {
            leaving |= s.exited.is_some() && s.may_print();
            // A terminal whose program has gone reports a hangup until it's closed
            let events = if room && s.may_print() { libc::POLLIN } else { 0 } | if s.input.is_empty() { 0 } else { libc::POLLOUT };
            if s.exited.is_none() && events != 0 {
                fds.push(libc::pollfd { fd: s.master, events, revents: 0 });
            }
        }
        let timeout = match look {
            _ if leaving && room => 0,
            Some(at) => at.saturating_duration_since(Instant::now()).as_millis() as i32 + 1,
            None => -1,
        };
        let events = unsafe { libc::poll(fds.as_mut_ptr(), fds.len() as _, timeout) };
        if look.is_some_and(|at| Instant::now() >= at) {
            look = None;
            desk.name_windows();
        } else if events > 0 && look.is_none() {
            look = Some(Instant::now() + LOOK_AFTER);
        }

        if let Some(n) = read(wire, &mut buf) {
            if n > 0 {
                decoder.push(&buf[..n]);
                taken = taken.wrapping_add(n as u32);
                encode(&mut desk.out, 0, ACK, &taken.to_le_bytes());
                while let Some(f) = decoder.next() {
                    desk.handle(f);
                }
            }
        }
        while read(children, &mut buf).is_some_and(|n| n > 0) {}
        desk.reap();
        if room {
            if let Some(n) = read(fifo, &mut buf) {
                asks.extend_from_slice(&buf[..n]);
                desk.ask(&mut asks);
            }
        }
        desk.pump();
    }
}
