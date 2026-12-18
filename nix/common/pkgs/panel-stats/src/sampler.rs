use std::{collections::HashMap, time::Instant};
#[cfg(target_os = "linux")]
use sysinfo::{Disks, Networks};
use sysinfo::{ProcessRefreshKind, ProcessesToUpdate, System};

#[cfg(target_os = "linux")]
#[path = "linux.rs"]
mod platform;
#[cfg(target_os = "macos")]
#[path = "macos.rs"]
mod platform;

#[derive(Clone, Copy, Debug, PartialEq, serde::Serialize, serde::Deserialize)]
pub enum Throttle {
    Percent(f32),
    // A counter advanced but no duration is available yet.
    Event,
}

#[derive(Default, serde::Serialize, serde::Deserialize)]
pub struct Hardware {
    pub throttle: Option<Throttle>,
    pub cpu_temp: Option<f32>,
    pub cpu_package: Option<f32>,
    pub watts: Option<f32>,
    pub volts: Option<f32>,
    pub gpu: Option<f32>,
    pub gpu_temp: Option<f32>,
    pub gpu_watts: Option<f32>,
    pub vram: Option<u64>,
    pub fans: Vec<(String, f32)>,
    pub pressure: Option<String>,
}

#[derive(serde::Serialize, serde::Deserialize)]
pub struct Process {
    pub start: Option<u64>,
    pub pid: u32,
    pub name: String,
    pub cpu: f32,
    pub memory: u64,
    pub io: Option<[f32; 2]>,
}

#[derive(serde::Serialize, serde::Deserialize)]
pub struct Link {
    pub ssid: Option<String>,
    pub gateway: Option<String>,
    pub signal: Option<i32>,
    pub name: String,
    pub kind: String,
    pub address: String,
    pub speed: Option<f32>,
    pub totals: [u64; 2],
}

#[derive(Default, serde::Serialize, serde::Deserialize)]
pub struct Sample {
    pub spec: String,
    pub cached: Option<u64>,
    pub wired: Option<u64>,
    pub compressed: Option<u64>,
    pub cpu_split: Option<[f32; 2]>,
    pub disk_total: Option<u64>,
    pub traffic: Vec<crate::traffic::Traffic>,
    pub traffic_error: bool,
    pub cpu: f32,
    pub cores: Vec<f32>,
    pub groups: Vec<usize>,
    pub performance_cores: Option<usize>,
    pub cpu_name: String,
    pub ghz: f32,
    pub used: u64,
    pub total: u64,
    pub swap: u64,
    pub free: Option<u64>,
    pub network: Option<[f32; 2]>,
    pub disk: Option<[f32; 2]>,
    pub links: Vec<Link>,
    pub processes: Vec<Process>,
    pub hw: Hardware,
}

impl Sample {
    pub fn memory(&self) -> f32 {
        self.used as f32 / self.total.max(1) as f32 * 100.
    }
}

// Compare only devices present in both samples so hotplug and counter resets
// never turn a device's lifetime totals into a one-second spike.
pub type Counters = HashMap<String, [u64; 2]>;

#[derive(Default)]
struct Rates(Option<(Instant, Counters)>);

impl Rates {
    fn update(&mut self, now: Instant, next: Counters) -> Option<[f32; 2]> {
        let (time, before) = self.0.replace((now, next))?;
        let dt = (now - time).as_secs_f32();
        let mut sum = [0.; 2];
        let mut valid = false;
        for (name, values) in &self.0.as_ref()?.1 {
            if let Some(old) = before.get(name)
                && dt > 0.
            {
                valid = true;
                for i in 0..2 {
                    sum[i] += values[i].saturating_sub(old[i]) as f32 / dt;
                }
            }
        }
        valid.then_some(sum)
    }
}

#[derive(Default)]
pub struct Sampler {
    system: System,
    #[cfg(target_os = "linux")]
    networks: Networks,
    #[cfg(target_os = "linux")]
    disks: Disks,
    network: Rates,
    disk: Rates,
    sensors: platform::Sensors,
    last: Option<Instant>,
    #[cfg(target_os = "linux")]
    traffic: Option<std::io::Result<crate::traffic::Watcher>>,
    cpu_time: Option<[u64; 3]>,
    last_io: HashMap<(u32, u64), [u64; 2]>,
    topology: Vec<Vec<usize>>,
}

#[derive(Clone, Copy, Default, PartialEq, serde::Serialize, serde::Deserialize)]
pub struct Request {
    pub idle: bool,
    pub processes: bool,
    pub io: bool,
    pub connections: bool,
    pub traffic: bool,
    pub memory: bool,
    pub cpu: bool,
    pub hidden: [bool; 6],
}

impl Request {
    pub fn interval(self) -> std::time::Duration {
        std::time::Duration::from_secs(if self.idle { 2 } else { 1 })
    }
}

impl Sampler {
    #[cfg(target_os = "linux")]
    pub fn set_traffic(&mut self, enabled: bool) {
        if enabled {
            self.traffic
                .get_or_insert_with(crate::traffic::Watcher::start);
        } else {
            self.traffic = None;
        }
    }

    pub fn read(&mut self, req: Request) -> Sample {
        #[cfg(target_os = "linux")]
        self.set_traffic(req.traffic);
        let now = Instant::now();
        let dt = self
            .last
            .replace(now)
            .map(|t| (now - t).as_secs_f32())
            .unwrap_or_default();
        let sys = &mut self.system;
        if req.idle {
            sys.refresh_cpu_usage();
        } else {
            sys.refresh_cpu_all();
        }
        sys.refresh_memory();
        let cpus = sys.cpus();
        if self.topology.iter().map(Vec::len).sum::<usize>() != cpus.len() {
            self.topology = platform::topology(cpus.len());
            #[cfg(target_os = "linux")]
            self.sensors.configure_throttle(&self.topology);
        }
        let mut sample = Sample {
            cpu: sys.global_cpu_usage(),
            cpu_name: cpus
                .first()
                .map(|cpu| cpu.brand().replace("(R)", "").replace("(TM)", ""))
                .unwrap_or_default(),
            ghz: cpus.iter().map(|c| c.frequency()).sum::<u64>() as f32
                / cpus.len().max(1) as f32
                / 1000.,
            cores: self
                .topology
                .iter()
                .flatten()
                .map(|&i| cpus[i].cpu_usage())
                .collect(),
            groups: self.topology.iter().map(Vec::len).collect(),
            used: sys.used_memory(),
            total: sys.total_memory(),
            swap: sys.used_swap(),
            hw: Hardware::default(),
            ..Sample::default()
        };

        #[cfg(target_os = "linux")]
        {
            sample.hw = self.sensors.read(now, req);
            if req.memory {
                platform::memory(&mut sample);
            }
            if let Some(watch) = &mut self.traffic {
                if let Some(rows) = watch.as_mut().ok().and_then(|w| w.sample()) {
                    sample.traffic = rows;
                } else {
                    sample.traffic_error = true;
                }
            }
            update_cpu(&mut self.cpu_time, platform::cpu_times(), &mut sample);
        }
        #[cfg(target_os = "macos")]
        self.sensors.sample(
            &mut sample,
            req,
            now,
            &mut self.cpu_time,
            &mut self.network,
            &mut self.disk,
        );
        if req.idle {
            self.last_io.clear();
            sample.cores.clear();
            sample.groups.clear();
        }
        #[cfg(target_os = "linux")]
        {
            if !req.hidden[2] {
                self.networks.refresh(true);
                let mut net = Counters::new();
                for (name, data) in self.networks.iter() {
                    let Some(kind) = platform::interface(name) else {
                        continue;
                    };
                    let totals = [data.total_received(), data.total_transmitted()];
                    net.insert(name.clone(), totals);
                    let address = data
                        .ip_networks()
                        .iter()
                        .find(|ip| ip.addr.is_ipv4())
                        .or(data.ip_networks().first())
                        .map(|ip| ip.addr.to_string())
                        .unwrap_or_default();
                    sample.links.push(Link {
                        name: name.clone(),
                        kind,
                        address,
                        totals,
                        speed: None,
                        signal: None,
                        ssid: None,
                        gateway: None,
                    });
                }
                sample
                    .links
                    .sort_by_key(|l| (l.address.is_empty(), l.name.clone()));
                sample.network = self.network.update(now, net);
                if req.connections {
                    for link in &mut sample.links {
                        platform::details(link);
                    }
                }
            }
            if !req.hidden[3] {
                if !req.idle {
                    if self.disks.list().is_empty() {
                        self.disks.refresh(true);
                    }
                    if let Some(d) = self
                        .disks
                        .list_mut()
                        .iter_mut()
                        .find(|d| d.mount_point() == std::path::Path::new("/"))
                    {
                        d.refresh_specifics(sysinfo::DiskRefreshKind::nothing().with_storage());
                        sample.disk_total = Some(d.total_space());
                        sample.free = Some(d.available_space());
                    }
                }
                sample.disk = self.disk.update(now, platform::disk_counters(&self.disks));
            }
        }

        let mut next = HashMap::new();
        if !req.idle && (req.processes || req.io) {
            let mut refresh = ProcessRefreshKind::nothing()
                .without_tasks()
                .with_cpu()
                .with_memory();
            if req.io {
                refresh = refresh.with_disk_usage();
            }
            sys.refresh_processes_specifics(ProcessesToUpdate::All, true, refresh);
            for (pid, proc) in sys.processes() {
                let pid = pid.as_u32();
                if proc.memory() == 0 && proc.cpu_usage() == 0. {
                    continue;
                }
                let io = if req.io && platform::can_read_io(pid) {
                    let key = (pid, proc.start_time());
                    let io = proc.disk_usage();
                    let current = [io.total_written_bytes, io.total_read_bytes];
                    next.insert(key, current);
                    self.last_io.get(&key).filter(|_| dt > 0.).map(|old| {
                        std::array::from_fn(|i| current[i].saturating_sub(old[i]) as f32 / dt)
                    })
                } else {
                    None
                };
                sample.processes.push(Process {
                    pid,
                    start: if req.processes {
                        platform::can_end(pid)
                    } else {
                        None
                    },
                    name: display_name(&proc.name().to_string_lossy()),
                    cpu: proc.cpu_usage(),
                    memory: proc.memory(),
                    io,
                });
            }
        }
        self.last_io = next;
        sample
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::Duration;
    #[test]
    fn background_skips_processes_and_expensive_sensors() {
        let req = Request {
            idle: true,
            ..Default::default()
        };
        assert_eq!(req.interval(), Duration::from_secs(2));
        assert_eq!(Request::default().interval(), Duration::from_secs(1));
        let mut sampler = Sampler::default();
        let s = sampler.read(req);
        assert!(s.hw.fans.is_empty() && s.hw.watts.is_none() && s.hw.gpu_watts.is_none());
        assert!(s.processes.is_empty() && s.traffic.is_empty() && s.cores.is_empty());
        let hidden = sampler.read(Request {
            hidden: [true; 6],
            ..req
        });
        assert!(
            hidden.hw.cpu_temp.is_none() && hidden.hw.gpu_temp.is_none() && hidden.hw.gpu.is_none()
        );
    }

    #[test]
    fn rates_ignore_new_devices_and_resets() {
        let mut rate = Rates::default();
        let now = Instant::now();
        assert_eq!(
            rate.update(now, Counters::from([("a".into(), [20, 40])])),
            None
        );
        assert_eq!(
            rate.update(
                now + Duration::from_secs(2),
                Counters::from([("a".into(), [10, 80]), ("b".into(), [900, 400])])
            ),
            Some([0., 20.])
        );
    }

    #[test]
    fn live_sample_only_reads_processes_on_request() {
        let mut sampler = Sampler::default();
        let first = sampler.read(Request::default());
        assert!(first.total > 0 && first.processes.is_empty());
        assert_eq!(first.groups.iter().sum::<usize>(), first.cores.len());
        assert!(!first.cores.is_empty());
        let next = sampler.read(Request {
            processes: true,
            ..Request::default()
        });
        assert!(next.processes.iter().any(|p| p.pid == std::process::id()));
        assert!(next.processes.iter().all(|p| p.io.is_none()));
    }
}

fn display_name(name: &str) -> String {
    let name = name.trim_start_matches('.');
    let name = name.split_once("-wr").map_or(name, |(n, _)| n);
    match name {
        "chrome" => "Google Chrome",
        "gnome-shell" => "GNOME Shell",
        "panel-stats-gp" | "panel-stats-gpu" => "Panel Stats",
        _ => name,
    }
    .to_owned()
}

pub use platform::terminate;
#[cfg(target_os = "macos")]
pub use platform::{app_icon, drag_mac, prepare_mac, show_mac};

fn memory_spec(kind: Option<&str>, speed: Option<u32>, mhz: Option<u32>) -> String {
    let mut parts = Vec::new();
    if let Some(k) = kind {
        parts.push(k.to_owned());
    }
    let clock = mhz.or_else(|| {
        speed
            .filter(|_| kind.is_some_and(|k| k.contains("DDR")))
            .map(|s| s / 2)
    });
    if let Some(m) = clock {
        parts.push(format!("{m} MHz"));
    }
    if let Some(s) = speed {
        parts.push(format!("{s} MT/s"));
    }
    parts.join(" · ")
}

fn update_cpu(last: &mut Option<[u64; 3]>, current: Option<[u64; 3]>, sample: &mut Sample) {
    if let Some(next) = current
        && let Some(old) = last.replace(next)
    {
        let diff: [u64; 3] = std::array::from_fn(|i| next[i].saturating_sub(old[i]));
        let total = diff.iter().sum::<u64>() as f32;
        if total > 0. {
            let (a, b) = (100. * diff[0] as f32 / total, 100. * diff[1] as f32 / total);
            sample.cpu = a + b;
            sample.cpu_split = Some([a, b]);
        }
    }
}
