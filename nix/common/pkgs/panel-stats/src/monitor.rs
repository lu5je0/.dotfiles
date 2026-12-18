// The tray and GPUI communicate over private pipes. Neither needs a socket,
// a writable runtime directory, or access to the other's UI objects.
use super::*;
use crate::host::{rings, send};
use serde_json::{Value, json};
use std::{
    io::{self, BufRead, Write},
    process::{Child, Command, Stdio},
    sync::mpsc,
    thread,
};

const SECOND: Duration = Duration::from_secs(1);

// Mutter fades the live surface for 150 ms. AppKit orders it out immediately.
const FADE: Duration = if cfg!(target_os = "linux") {
    Duration::from_millis(150)
} else {
    Duration::ZERO
};

#[derive(Default)]
struct Lifetime {
    open: bool,
    release: Option<Instant>,
}

impl Lifetime {
    fn show(&mut self) {
        self.open = true;
        self.release = None;
    }
    fn hide(&mut self, now: Instant) {
        self.open = false;
        self.release = Some(now + FADE);
    }
}

enum Work {
    Sample(Request),
    #[cfg(target_os = "linux")]
    Traffic(bool),
}

enum Event {
    Host(String),
    End,
    Ui(u32, Value),
    Exited(u32),
    Sample(Box<Sample>),
}

struct WindowProcess {
    child: Child,
    input: mpsc::SyncSender<String>,
}

impl WindowProcess {
    fn start(tx: mpsc::Sender<Event>) -> io::Result<Self> {
        let mut child = Command::new(std::env::current_exe()?)
            .arg("--hosted")
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .spawn()?;
        let pid = child.id();
        send(json!({"pid":pid}));
        let mut input = child.stdin.take().unwrap();
        let output = child.stdout.take().unwrap();
        // Never let a cold graphics driver or a full pipe block tray clicks.
        let (writer, rx) = mpsc::sync_channel::<String>(16);
        thread::spawn(move || {
            for command in rx {
                if writeln!(input, "{command}").is_err() {
                    break;
                }
            }
        });
        thread::spawn(move || {
            for line in io::BufReader::new(output)
                .lines()
                .map_while(std::result::Result::ok)
            {
                if let Ok(value) = serde_json::from_str(&line) {
                    if tx.send(Event::Ui(pid, value)).is_err() {
                        return;
                    }
                }
            }
            let _ = tx.send(Event::Exited(pid));
        });
        Ok(Self {
            child,
            input: writer,
        })
    }
}

impl Drop for WindowProcess {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

struct Monitor {
    tx: mpsc::Sender<Event>,
    panel: Option<WindowProcess>,
    life: Lifetime,
    history: History,
    latest: Sample,
    prefs: Preferences,
    next: Instant,
    request: Request,
}

impl Monitor {
    fn new(tx: mpsc::Sender<Event>, prefs: Preferences) -> Self {
        Self {
            tx,
            panel: None,
            life: Lifetime::default(),
            history: History::default(),
            latest: Sample::default(),
            prefs,
            next: Instant::now(),
            request: Request::default(),
        }
    }
    fn post(&self, line: String) {
        if let Some(window) = &self.panel {
            let _ = window.input.try_send(line);
        }
    }
    fn prepare(&mut self) {
        if self.panel.is_some() {
            return;
        }
        match WindowProcess::start(self.tx.clone()) {
            Ok(panel) => {
                self.panel = Some(panel);
                self.post(serde_json::to_string(&self.latest).unwrap());
                self.post(self.history.seed());
            }
            Err(err) => {
                send(json!({"error":err.to_string()}));
                self.release();
            }
        }
    }
    fn release(&mut self) {
        self.life = Lifetime::default();
        self.panel = None;
        self.request = Request::default();
        send(json!({"pid":0}));
    }
    fn hide(&mut self) {
        self.life.hide(Instant::now());
        self.request = Request::default();
        self.next = Instant::now();
        send(json!({"hide":true}));
    }
    fn command(&mut self, line: String) {
        let now = Instant::now();
        match line.split_whitespace().next().unwrap_or_default() {
            "hide" => self.hide(),
            "show" => {
                self.life.show();
                self.prepare();
                self.post(line);
                self.request = Request {
                    hidden: ALL.map(|card| self.prefs.hidden.contains(&card)),
                    processes: !self.prefs.hide_processes,
                    ..Default::default()
                };
                self.next = now;
            }
            _ => self.post(line),
        }
    }
    fn update(&mut self, message: Value) {
        if message["hide"] == true && self.life.open {
            self.hide();
        }
        if message["settings"] == true {
            self.prefs = Preferences::load();
            self.status();
        }
        if message["action"].is_string() {
            send(message);
            return;
        }
        if let Ok(request) = serde_json::from_value::<Request>(message["request"].clone())
            && self.life.open
            && request != self.request
        {
            // Navigating between live views changes what the next tick reads,
            // without inserting an extra sample into the rate calculations.
            if request.idle != self.request.idle {
                self.next = Instant::now();
            }
            self.request = request;
        }
    }
    fn status(&self) {
        send(rings(&self.latest, self.prefs.light));
    }
    fn frame(&mut self, sample: Sample) {
        self.history.record(&sample, Instant::now());
        self.latest = sample;
        self.status();
        if self.life.open {
            self.post(serde_json::to_string(&self.latest).unwrap());
        }
    }
}

pub fn run() {
    let (tx, rx) = mpsc::channel();
    let input = tx.clone();
    thread::spawn(move || {
        for command in io::stdin()
            .lock()
            .lines()
            .map_while(std::result::Result::ok)
        {
            if input.send(Event::Host(command)).is_err() {
                return;
            }
        }
        let _ = input.send(Event::End);
    });
    let (worker, requests) = mpsc::channel::<Work>();
    let result = tx.clone();
    thread::spawn(move || {
        let mut sampler = Sampler::default();
        for work in requests {
            let req = match work {
                Work::Sample(req) => req,
                #[cfg(target_os = "linux")]
                Work::Traffic(enabled) => {
                    sampler.set_traffic(enabled);
                    continue;
                }
            };
            let sample = sampler.read(req);
            if result.send(Event::Sample(Box::new(sample))).is_err() {
                break;
            }
        }
    });
    let mut m = Monitor::new(tx, Preferences::load());
    let mut busy = false;
    #[cfg(target_os = "linux")]
    let mut traffic = false;
    loop {
        let now = Instant::now();
        if m.life.release.is_some_and(|t| t <= now) {
            m.release();
        }
        // Start/stop NetHogs on tab changes without waking the full sampler.
        #[cfg(target_os = "linux")]
        if traffic != m.request.traffic {
            traffic = m.request.traffic;
            if worker.send(Work::Traffic(traffic)).is_err() {
                break;
            }
        }
        if now >= m.next && !busy {
            let mut req = m.request;
            req.idle |= !m.life.open;
            req.hidden = ALL.map(|card| m.prefs.hidden.contains(&card));
            if worker.send(Work::Sample(req)).is_err() {
                break;
            }
            busy = true;
            m.next = now + req.interval();
        }
        let deadline = [m.life.release, (!busy).then_some(m.next)]
            .into_iter()
            .flatten()
            .min()
            .unwrap_or(now + SECOND);
        let Ok(event) = rx.recv_timeout(deadline.saturating_duration_since(Instant::now())) else {
            continue;
        };
        match event {
            Event::Host(cmd) => m.command(cmd),
            Event::End => break,
            Event::Sample(s) => {
                busy = false;
                m.frame(*s);
            }
            Event::Ui(pid, v) if m.panel.as_ref().is_some_and(|w| w.child.id() == pid) => {
                m.update(v)
            }
            Event::Exited(pid) if m.panel.as_ref().is_some_and(|w| w.child.id() == pid) => {
                m.release()
            }
            _ => {}
        }
    }
}

#[cfg(test)]
mod tests {
    use super::{Duration, FADE, Instant, Lifetime};
    #[test]
    fn switches_keep_the_pending_tick() {
        use super::*;
        let mut m = Monitor::new(mpsc::channel().0, Preferences::default());
        m.life.show();
        let deadline = Instant::now() + SECOND;
        m.next = deadline;
        for card in ALL {
            for page in [Page::Detail(card), Page::Home] {
                let request = page.request(true, &m.prefs, true);
                m.update(json!({"request": request}));
                assert!(m.request == request);
                assert_eq!(m.next, deadline);
            }
        }
    }

    #[test]
    fn release_after_fade_unless_reopened() {
        let mut life = Lifetime::default();
        let t = Instant::now();
        life.show();
        assert!(life.release.is_none());
        life.hide(t);
        assert_eq!(life.release, Some(t + FADE));
        assert!(life.release.unwrap() <= t + Duration::from_millis(150));
        life.show();
        assert!(life.release.is_none());
    }
}
