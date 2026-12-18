mod chart;
mod host;
mod icons;
mod input;
mod monitor;
mod sampler;
mod traffic;
mod ui;

use chart::{ALL, Card, History};
use gpui::{prelude::*, *};
use sampler::{Request, Sample, Sampler};
use std::{
    borrow::Cow,
    path::PathBuf,
    time::{Duration, Instant},
};

const BLUE: u32 = 0x99c6fa;
const MINT: u32 = 0x84d0b7;
const WHITE: u32 = 0xf1f3f5;
const MUTED: u32 = 0xb4bcc7;
const DIM: u32 = 0x99a3b1;
const SURFACE: u32 = 0x32363c;
const WIDTH: f32 = 376.;
const HEIGHT: f32 = 654.;

struct Assets;
impl AssetSource for Assets {
    fn load(&self, path: &str) -> gpui::Result<Option<Cow<'static, [u8]>>> {
        macro_rules! icons {
            ($($name:literal),*)=>{match path {
                $($name => &include_bytes!(concat!("../shared/icons/",$name,".svg"))[..],)*
                _=>return Ok(None),
            }};
        }
        #[cfg(target_os = "linux")]
        if path == "gnome" {
            return Ok(std::fs::read("/run/current-system/sw/share/icons/Adwaita/symbolic/places/start-here-symbolic.svg").ok().map(Cow::Owned));
        }
        let bytes = icons!(
            "rings",
            "pin",
            "pin-fill",
            "back",
            "settings",
            "close",
            "cpu",
            "memory",
            "network",
            "disk",
            "gpu",
            "fan",
            "end",
            "search",
            "processes"
        );
        Ok(Some(Cow::Borrowed(bytes)))
    }
    fn list(&self, _: &str) -> gpui::Result<Vec<SharedString>> {
        Ok(Vec::new())
    }
}

fn bytes(mut n: f32) -> String {
    for unit in ["B", "KiB", "MiB", "GiB", "TiB"] {
        if n < 1024. || unit == "TiB" {
            return if n >= 100. || unit == "B" {
                format!("{n:.0} {unit}")
            } else {
                format!("{n:.1} {unit}")
            };
        }
        n /= 1024.;
    }
    unreachable!()
}
fn rate(n: f32) -> String {
    let (divisor, unit) = if n >= 1e9 {
        (1e9, "GB/s")
    } else if n >= 1e6 {
        (1e6, "MB/s")
    } else if n >= 1e3 {
        (1e3, "KB/s")
    } else {
        (1., "B/s")
    };
    let value = n / divisor;
    if divisor > 1. && value < 100. {
        format!("{value:.1} {unit}")
    } else {
        format!("{value:.0} {unit}")
    }
}

#[derive(Default, serde::Serialize, serde::Deserialize)]
#[serde(default)]
struct Preferences {
    light: bool,
    hidden: Vec<Card>,
    hide_processes: bool,
}

impl Preferences {
    fn path() -> Option<PathBuf> {
        let dir = std::env::var_os("XDG_CONFIG_HOME")
            .map(PathBuf::from)
            .filter(|p| p.is_absolute())
            .or_else(|| std::env::var_os("HOME").map(|home| PathBuf::from(home).join(".config")))?;
        Some(dir.join("panel-stats.json"))
    }
    fn load() -> Self {
        let saved: serde_json::Value = Self::path()
            .and_then(|path| std::fs::read(path).ok())
            .and_then(|json| serde_json::from_slice(&json).ok())
            .unwrap_or_default();
        Self {
            light: saved["statusTheme"] == "white",
            hidden: ALL
                .into_iter()
                .filter(|c| saved["visible"][c.icon()] == false)
                .collect(),
            hide_processes: saved["visible"]["processes"] == false,
        }
    }
    fn save(&self) -> std::io::Result<()> {
        let path = Self::path().ok_or(std::io::ErrorKind::NotFound)?;
        std::fs::create_dir_all(path.parent().unwrap())?;
        let mut visible = serde_json::json!({"processes":!self.hide_processes});
        for card in ALL {
            visible[card.icon()] = (!self.hidden.contains(&card)).into();
        }
        let data =
            serde_json::json!({"statusTheme":if self.light{"white"}else{"dark"},"visible":visible});
        let temp = path.with_extension(format!("{}.tmp", std::process::id()));
        std::fs::write(&temp, serde_json::to_vec(&data)?)?;
        std::fs::rename(temp, path)
    }
}

#[derive(Clone, Copy, Default, PartialEq, Eq)]
enum Page {
    #[default]
    Home,
    Detail(Card),
    Settings,
}

impl Page {
    fn request(self, visible: bool, prefs: &Preferences, traffic: bool) -> Request {
        let active = visible && self != Page::Settings;
        let hidden = ALL.map(|card| prefs.hidden.contains(&card));
        if !active {
            return Request {
                hidden,
                idle: true,
                ..Default::default()
            };
        }
        Request {
            idle: false,
            processes: match self {
                Page::Home => !prefs.hide_processes,
                Page::Detail(Card::Cpu | Card::Memory) => true,
                _ => false,
            },
            io: self == Page::Detail(Card::Disk),
            connections: self == Page::Detail(Card::Network) && !traffic,
            traffic: self == Page::Detail(Card::Network) && traffic,
            memory: self == Page::Detail(Card::Memory),
            cpu: self == Page::Detail(Card::Cpu),
            hidden,
        }
    }
}

struct Panel {
    visible: bool,
    hosted: bool,
    refresh: async_channel::Sender<()>,
    focus: FocusHandle,
    page: Page,
    prefs: Preferences,
    save_error: bool,
    sample: Sample,
    previous: Vec<f32>,
    updated: Instant,
    history: History,
    seconds: u32,
    memory_sort: bool,
    read_sort: bool,
    traffic: bool,
    filter: input::Search,
    confirm: Option<(u32, u64, String)>,
    error: Option<String>,
    login: bool,
    query: input::Search,
    searching: bool,
    pinned: bool,
}

impl Panel {
    fn wake(&self) {
        if self.hosted {
            host::send(serde_json::json!({"request":self.request()}));
        } else {
            let _ = self.refresh.try_send(());
        }
    }
    fn accept(&mut self, sample: Sample, cx: &mut Context<Self>) {
        self.updated = Instant::now();
        self.history.record(&sample, self.updated);
        self.previous = std::mem::take(&mut self.sample.cores);
        self.sample = sample;
        if !self.visible || self.page == Page::Settings {
            return;
        }
        cx.notify();
        let visible = self.page == Page::Detail(Card::Cpu)
            || (self.page == Page::Home && !self.prefs.hidden.contains(&Card::Cpu));
        if visible {
            let delta = self
                .previous
                .iter()
                .zip(&self.sample.cores)
                .map(|(a, b)| (a - b).abs())
                .fold(0f32, f32::max);
            let frames = (delta / 3.).ceil().min(9.) as u32;
            if frames < 2 {
                self.previous.clear();
                return;
            }
            // Limit updates to visible movement, independent of the display refresh rate.
            let start = self.updated;
            cx.spawn(async move |this, cx| {
                for _ in 0..frames {
                    Timer::after(Duration::from_millis(240 / frames as u64)).await;
                    if !this
                        .update(cx, |panel, cx| {
                            if !panel.visible || panel.updated != start {
                                return false;
                            }
                            cx.notify();
                            true
                        })
                        .unwrap_or(false)
                    {
                        break;
                    }
                }
            })
            .detach();
        }
    }
    fn request(&self) -> Request {
        self.page.request(self.visible, &self.prefs, self.traffic)
    }
    fn new(window: &mut Window, cx: &mut Context<Self>) -> Self {
        let hosted = std::env::args().any(|arg| arg == "--hosted");
        let focus = cx.focus_handle();
        focus.focus(window);
        let (refresh, rx) = async_channel::bounded(1);
        cx.observe_window_activation(window, |panel, window, cx| {
            if panel.visible && !panel.pinned && !window.is_window_active() {
                panel.dismiss(cx);
            }
        })
        .detach();
        if !hosted {
            cx.spawn(async move |this, cx| {
                let mut sampler = Sampler::default();
                loop {
                    let Ok(request) = this.update(cx, |panel, _| panel.request()) else {
                        break;
                    };
                    let start = Instant::now();
                    let (next, sample) = cx
                        .background_executor()
                        .spawn(async move {
                            let sample = sampler.read(request);
                            (sampler, sample)
                        })
                        .await;
                    sampler = next;
                    if this
                        .update(cx, |panel, cx| {
                            panel.accept(sample, cx);
                        })
                        .is_err()
                    {
                        break;
                    }
                    let deadline = start + request.interval();
                    while futures_lite::future::race(
                        async {
                            Timer::after(deadline.saturating_duration_since(Instant::now())).await;
                            false
                        },
                        async { rx.recv().await.is_ok() },
                    )
                    .await
                    {
                        let Ok(next) = this.update(cx, |panel, _| panel.request()) else {
                            return;
                        };
                        if next.idle != request.idle {
                            break;
                        }
                        #[cfg(target_os = "linux")]
                        sampler.set_traffic(next.traffic);
                    }
                }
            })
            .detach();
        }
        let panel = Self {
            visible: !hosted,
            hosted,
            refresh,
            focus,
            page: Page::Home,
            prefs: Preferences::load(),
            save_error: false,
            sample: Sample::default(),
            previous: Vec::new(),
            updated: Instant::now(),
            history: History::default(),
            seconds: 60,
            memory_sort: false,
            read_sort: false,
            traffic: false,
            filter: input::Search::default(),
            confirm: None,
            error: None,
            login: true,
            query: input::Search::default(),
            searching: false,
            pinned: false,
        };
        if hosted {
            panel.commands(window, cx);
        }
        panel
    }
}

fn main() {
    if std::env::args().any(|a| a == "--monitor") {
        monitor::run();
        return;
    }
    let hosted = std::env::args().any(|arg| arg == "--hosted");
    #[cfg(target_os = "macos")]
    if hosted {
        sampler::prepare_mac();
    }
    Application::new().with_assets(Assets).run(move |cx| {
        cx.on_window_closed(|cx| cx.quit()).detach();
        let bounds = Bounds::centered(None, size(px(WIDTH), px(HEIGHT)), cx);
        cx.open_window(
            WindowOptions {
                focus: !hosted,
                show: !hosted || cfg!(target_os = "linux"),
                kind: if cfg!(target_os = "macos") && hosted {
                    WindowKind::PopUp
                } else {
                    WindowKind::Normal
                },
                app_id: Some("com.lu5je0.panel-stats-gpui".into()),
                window_bounds: Some(WindowBounds::Windowed(bounds)),
                titlebar: None,
                is_resizable: false,
                is_minimizable: false,
                window_decorations: Some(WindowDecorations::Client),
                window_background: WindowBackgroundAppearance::Transparent,
                ..Default::default()
            },
            |window, cx| cx.new(|cx| Panel::new(window, cx)),
        )
        .expect("打开系统监控面板失败");
        if !hosted {
            cx.activate(true);
        }
    });
}

#[cfg(test)]
mod tests {
    use super::{ALL, Duration, Page, Preferences};

    #[test]
    fn every_detail_uses_the_live_interval() {
        let prefs = Preferences {
            hide_processes: true,
            ..Default::default()
        };
        for page in ALL
            .map(Page::Detail)
            .into_iter()
            .chain([Page::Home, Page::Settings])
        {
            for traffic in [false, true] {
                let req = page.request(true, &prefs, traffic);
                assert_eq!(
                    req.interval(),
                    Duration::from_secs(if page == Page::Settings { 2 } else { 1 })
                );
                assert_eq!(
                    page.request(false, &prefs, traffic).interval(),
                    Duration::from_secs(2)
                );
            }
        }
    }
}
