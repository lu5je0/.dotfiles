use super::{Counters, Hardware, Throttle};
use std::{
    collections::BTreeMap,
    fs,
    path::{Path, PathBuf},
    time::Instant,
};

fn text(path: impl AsRef<Path>) -> String {
    fs::read_to_string(path)
        .unwrap_or_default()
        .trim()
        .to_owned()
}

fn value(path: impl AsRef<Path>) -> Option<f32> {
    text(path).parse().ok()
}

pub fn topology(count: usize) -> Vec<Vec<usize>> {
    let mut groups = BTreeMap::<_, Vec<_>>::new();
    for i in 0..count {
        let dir = PathBuf::from(format!("/sys/devices/system/cpu/cpu{i}/topology"));
        let package = text(dir.join("physical_package_id"));
        let id = text(dir.join("core_id")).parse().unwrap_or(i);
        groups.entry((package, id)).or_default().push(i);
    }
    let mut groups = groups.into_values().collect::<Vec<_>>();
    groups.sort_by_key(|v| std::cmp::Reverse(v.len()));
    groups
}

pub fn interface(name: &str) -> Option<String> {
    let dir = Path::new("/sys/class/net").join(name);
    if !dir.join("device").exists() || text(dir.join("operstate")) != "up" {
        return None;
    }
    Some(
        if dir.join("wireless").exists() {
            "Wi-Fi"
        } else {
            "以太网"
        }
        .into(),
    )
}

pub fn disk_counters(_: &sysinfo::Disks) -> Counters {
    text("/proc/diskstats")
        .lines()
        .filter_map(|line| {
            let fields: Vec<_> = line.split_whitespace().collect();
            let name = *fields.get(2)?;
            if !Path::new("/sys/block").join(name).join("device").exists() {
                return None;
            }
            let bytes = |i: usize| fields.get(i)?.parse::<u64>().ok()?.checked_mul(512);
            Some((name.to_string(), [bytes(9)?, bytes(5)?]))
        })
        .collect()
}

pub fn can_read_io(pid: u32) -> bool {
    fs::File::open(format!("/proc/{pid}/io")).is_ok()
}

fn in0_multiplier(vendor: &str, board: &str) -> f32 {
    match (vendor, board) {
        ("Maxsun", "MS-Terminator Z790M D5") => 2.,
        _ => 1.,
    }
}

fn nct6798_core_volts(millivolts: f32) -> f32 {
    static MULTIPLIER: std::sync::LazyLock<f32> = std::sync::LazyLock::new(|| {
        in0_multiplier(
            &text("/sys/class/dmi/id/board_vendor"),
            &text("/sys/class/dmi/id/board_name"),
        )
    });
    millivolts * *MULTIPLIER / 1000.
}

struct ThermalCounter {
    count: PathBuf,
    millis: PathBuf,
    previous: Option<(u64, u64)>,
}

impl ThermalCounter {
    fn read(&mut self, elapsed_ms: f32) -> Option<Throttle> {
        let current = text(&self.count)
            .parse()
            .ok()
            .zip(text(&self.millis).parse().ok());
        let previous = std::mem::replace(&mut self.previous, current)?;
        throttle_delta(previous, current?, elapsed_ms)
    }
}

fn throttle_delta(previous: (u64, u64), current: (u64, u64), elapsed_ms: f32) -> Option<Throttle> {
    if !(1.0..=4000.).contains(&elapsed_ms) {
        return None;
    }
    let events = current.0.checked_sub(previous.0)?;
    let millis = current.1.checked_sub(previous.1)?;
    if events > 0 && millis == 0 {
        return Some(Throttle::Event);
    }
    Some(Throttle::Percent(
        (millis as f32 * 100. / elapsed_ms).min(100.),
    ))
}

#[derive(Default)]
pub struct Sensors {
    thermal: Vec<ThermalCounter>,
    last_thermal: Option<Instant>,
    energy: Option<(Instant, u64)>,
}

impl Sensors {
    pub fn configure_throttle(&mut self, topology: &[Vec<usize>]) {
        self.thermal.clear();
        self.last_thermal = None;
        let mut packages = std::collections::BTreeSet::new();
        for &cpu in topology.iter().filter_map(|group| group.first()) {
            let root = PathBuf::from(format!("/sys/devices/system/cpu/cpu{cpu}"));
            let dir = root.join("thermal_throttle");
            if !dir.is_dir() {
                continue;
            }
            // One logical CPU per core and one per package. Package events
            // are broadcast to every CPU, so never add these counters.
            for scope in ["core", "package"] {
                let count = dir.join(format!("{scope}_throttle_count"));
                let millis = dir.join(format!("{scope}_throttle_total_time_ms"));
                if !count.exists() || !millis.exists() {
                    continue;
                }
                if scope == "package"
                    && !packages.insert(text(root.join("topology/physical_package_id")))
                {
                    continue;
                }
                self.thermal.push(ThermalCounter {
                    count,
                    millis,
                    previous: None,
                });
            }
        }
    }

    fn throttle(&mut self, now: Instant) -> Option<Throttle> {
        let elapsed = self
            .last_thermal
            .replace(now)
            .map_or(0., |t| (now - t).as_secs_f32() * 1000.);
        // The busiest sensor gives a bounded time share even when several
        // cores throttle together. Count-only events have no numeric duration.
        self.thermal
            .iter_mut()
            .filter_map(|counter| counter.read(elapsed))
            .max_by(|a, b| {
                let rank = |v: &Throttle| match v {
                    Throttle::Percent(p) => *p,
                    Throttle::Event => f32::MIN_POSITIVE,
                };
                rank(a).total_cmp(&rank(b))
            })
    }
    pub fn read(&mut self, now: Instant, req: super::Request) -> Hardware {
        let mut hw = Hardware::default();
        if req.hidden[0] {
            self.last_thermal = None;
        } else {
            hw.throttle = self.throttle(now);
        }
        if req.idle || req.hidden[0] {
            self.energy = None;
        } else if let Ok(energy) = text("/sys/class/powercap/intel-rapl:0/energy_uj").parse::<u64>()
            && let Some((last, prev)) = self.energy.replace((now, energy))
            && let Some(delta) = energy.checked_sub(prev)
            && now > last
        {
            hw.watts = Some(delta as f32 / 1e6 / (now - last).as_secs_f32());
        }
        for entry in fs::read_dir("/sys/class/hwmon")
            .into_iter()
            .flatten()
            .flatten()
        {
            let dir = entry.path();
            let driver = text(dir.join("name"));
            let temp = || value(dir.join("temp1_input")).map(|v| v / 1000.);
            match driver.as_str() {
                "coretemp" | "k10temp" | "zenpower" if !req.hidden[0] => {
                    let reading = temp();
                    if text(dir.join("temp1_label")).starts_with("Package id ") {
                        hw.cpu_package = reading;
                    }
                    hw.cpu_temp = hw.cpu_package.or(reading);
                }
                "amdgpu" if !req.hidden[4] => {
                    // Avoid waking a runtime-suspended discrete GPU for telemetry.
                    if req.idle
                        && matches!(
                            text(dir.join("device/power/runtime_status")).as_str(),
                            "suspending" | "suspended" | "resuming"
                        )
                    {
                        continue;
                    }
                    hw.gpu = value(dir.join("device/gpu_busy_percent"));
                    hw.gpu_temp = temp();
                    if req.idle {
                        continue;
                    }
                    hw.vram = text(dir.join("device/mem_info_vram_used")).parse().ok();
                    hw.gpu_watts = value(dir.join("power1_average"))
                        .or_else(|| value(dir.join("power1_input")))
                        .map(|v| v / 1e6);
                }
                _ if req.idle => continue,
                _ => {
                    if req.cpu && driver == "nct6798" && !dir.join("in0_label").exists() {
                        hw.volts = value(dir.join("in0_input")).map(nct6798_core_volts);
                    }
                    if req.hidden[5]
                        || !["nct", "it87", "asus", "thinkpad", "dell_smm"]
                            .iter()
                            .any(|prefix| driver.starts_with(prefix))
                    {
                        continue;
                    }
                    for i in 1..=12 {
                        if let Some(rpm) = value(dir.join(format!("fan{i}_input"))) {
                            hw.fans.push((format!("主板风扇 {i}"), rpm));
                        }
                    }
                }
            }
        }
        hw.fans.sort_by(|a, b| b.1.total_cmp(&a.1));
        hw
    }
}

fn route(name: &str) -> Option<String> {
    text("/proc/net/route").lines().find_map(|line| {
        let mut fields = line.split_whitespace();
        if fields.next()? != name || fields.next()? != "00000000" {
            return None;
        }
        let raw = u32::from_str_radix(fields.next()?, 16).ok()?;
        Some(std::net::Ipv4Addr::from(raw.to_ne_bytes()).to_string())
    })
}

pub fn details(link: &mut super::Link) {
    link.gateway = route(&link.name);
    if link.kind != "Wi-Fi" {
        link.speed =
            value(Path::new("/sys/class/net").join(&link.name).join("speed")).filter(|v| *v > 0.);
        return;
    }
    let Ok(output) = std::process::Command::new("iw")
        .args(["dev", &link.name, "link"])
        .output()
    else {
        return;
    };
    for line in String::from_utf8_lossy(&output.stdout).lines() {
        let Some((k, v)) = line.trim().split_once(": ") else {
            continue;
        };
        match k {
            "SSID" => link.ssid = Some(v.to_owned()),
            "tx bitrate" => link.speed = v.split_whitespace().next().and_then(|v| v.parse().ok()),
            "signal" => link.signal = v.split_whitespace().next().and_then(|v| v.parse().ok()),
            _ => {}
        }
    }
}

fn memory_spec(raw: &str) -> String {
    let mut slots = BTreeMap::<&str, BTreeMap<_, _>>::new();
    for line in raw.lines() {
        let Some((id, field)) = line
            .strip_prefix("E:MEMORY_DEVICE_")
            .and_then(|l| l.split_once('_'))
        else {
            continue;
        };
        if let Some((k, v)) = field.split_once('=') {
            slots.entry(id).or_default().insert(k, v);
        }
    }
    let mut types = std::collections::BTreeSet::new();
    let mut rates = std::collections::BTreeSet::new();
    for slot in slots.into_values() {
        if slot.get("PRESENT") == Some(&"0") {
            continue;
        }
        if let Some(kind) = slot.get("TYPE").filter(|k| k.contains("DDR")) {
            types.insert(*kind);
        }
        if let Some(speed) = ["CONFIGURED_SPEED_MTS", "SPEED_MTS"]
            .iter()
            .find_map(|k| slot.get(k)?.parse::<u32>().ok().filter(|v| *v > 0))
        {
            rates.insert(speed);
        }
    }
    let kind = if types.len() == 1 {
        types.first().copied()
    } else {
        None
    };
    let speed = if rates.len() == 1 {
        rates.first().copied()
    } else {
        None
    };
    super::memory_spec(kind, speed, None)
}

pub fn memory(sample: &mut super::Sample) {
    static SPEC: std::sync::OnceLock<String> = std::sync::OnceLock::new();
    sample.spec = SPEC
        .get_or_init(|| memory_spec(&text("/run/udev/data/+dmi:id")))
        .clone();
    sample.cached = text("/proc/meminfo").lines().find_map(|l| {
        l.strip_prefix("Cached:")?
            .split_whitespace()
            .next()?
            .parse::<u64>()
            .ok()
            .map(|v| v * 1024)
    });
}

fn identity(pid: u32) -> Option<(u64, String)> {
    let stat = text(format!("/proc/{pid}/stat"));
    let (name, rest) = stat.rsplit_once(") ")?;
    Some((
        rest.split_whitespace().nth(19)?.parse().ok()?,
        name.split_once('(')?.1.to_owned(),
    ))
}

fn permitted(pid: u32, name: &str) -> bool {
    use std::os::unix::fs::MetadataExt;
    // Only allow a regular process belonging to this user. Never kill the
    // monitor, session shell, login manager, keyring or main D-Bus services.
    let uid = unsafe { libc::getuid() };
    pid > 1
        && pid != std::process::id()
        && pid != unsafe { libc::getppid() } as u32
        && ![
            "gnome-shell",
            "gnome-session",
            "gnome-keyring",
            "gdm-",
            "dbus-",
            "systemd",
            "Xwayland",
            "kwin",
            "plasmashell",
            ".panel-stats",
            "panel-stats",
        ]
        .iter()
        .any(|prefix| name.trim_start_matches('.').starts_with(prefix))
        && fs::metadata(format!("/proc/{pid}")).is_ok_and(|m| m.uid() == uid)
}

pub fn can_end(pid: u32) -> Option<u64> {
    let (id, name) = identity(pid)?;
    permitted(pid, &name).then_some(id)
}

pub fn terminate(pid: u32, start: u64) -> Result<(), String> {
    use std::os::fd::{AsRawFd, FromRawFd, OwnedFd};
    // Acquire a stable kernel handle before rechecking ownership and start time.
    let fd = unsafe { libc::syscall(libc::SYS_pidfd_open, pid, 0u32) };
    if fd < 0 {
        return Err(std::io::Error::last_os_error().to_string());
    }
    let fd = unsafe { OwnedFd::from_raw_fd(fd as i32) };
    if can_end(pid) != Some(start) {
        return Err("目标进程已变化或受保护".into());
    }
    let rc = unsafe {
        libc::syscall(
            libc::SYS_pidfd_send_signal,
            fd.as_raw_fd(),
            libc::SIGTERM,
            std::ptr::null::<libc::siginfo_t>(),
            0u32,
        )
    };
    if rc < 0 {
        return Err(std::io::Error::last_os_error().to_string());
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    #[test]
    fn throttle_is_an_interval_share_not_a_lifetime_total() {
        use super::{Throttle::*, throttle_delta};
        let base = (7, 600);
        assert_eq!(throttle_delta(base, base, 1000.), Some(Percent(0.)));
        assert_eq!(throttle_delta(base, (8, 920), 1000.), Some(Percent(32.)));
        assert_eq!(throttle_delta(base, (8, 920), 2000.), Some(Percent(16.)));
        assert_eq!(throttle_delta(base, (8, 600), 1000.), Some(Event));
        assert_eq!(throttle_delta(base, (8, 2600), 1000.), Some(Percent(100.)));
        assert_eq!(throttle_delta(base, (0, 0), 1000.), None);
        assert_eq!(throttle_delta(base, (8, 920), 6000.), None);
    }

    #[test]
    fn voltage_override_is_board_specific() {
        let board = "MS-Terminator Z790M D5";
        assert_eq!(super::in0_multiplier("Maxsun", board), 2.);
        assert_eq!(super::in0_multiplier("Maxsun", "MS-Terminator Z790M"), 1.);
        assert_eq!(super::in0_multiplier("", board), 1.);
        assert_eq!(super::in0_multiplier("", ""), 1.);
    }

    #[test]
    fn memory_clock_and_missing_slots() {
        assert_eq!(
            super::memory_spec(
                "E:MEMORY_DEVICE_1_TYPE=DDR5\nE:MEMORY_DEVICE_1_CONFIGURED_SPEED_MTS=6800\nE:MEMORY_DEVICE_0_TYPE=Unknown"
            ),
            "DDR5 · 3400 MHz · 6800 MT/s"
        );
        assert_eq!(super::memory_spec(""), "");
    }
    #[test]
    fn shell_and_current_process_are_protected() {
        assert!(!super::permitted(22, ".gnome-shell-wr"));
        assert!(super::can_end(std::process::id()).is_none());
    }
}

pub fn cpu_times() -> Option<[u64; 3]> {
    let raw = text("/proc/stat");
    let mut values = raw
        .lines()
        .next()?
        .split_whitespace()
        .skip(1)
        .map(|s| s.parse::<u64>().ok());
    let [user, nice, system, idle, wait, irq, soft, steal] =
        std::array::from_fn(|_| values.next().flatten().unwrap_or_default());
    Some([user + nice, system + irq + soft + steal, idle + wait])
}
