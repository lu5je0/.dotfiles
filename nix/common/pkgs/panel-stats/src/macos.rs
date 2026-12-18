use super::{Counters, Link, Rates, Request, Sample, memory_spec, update_cpu};
use crate::traffic::{Traffic, nettop};
use serde_json::Value;
use std::{
    collections::BTreeMap,
    ffi::{CStr, c_char},
    sync::Arc,
    time::Instant,
};

unsafe extern "C" {
    fn panel_sample(
        active: bool,
        network: bool,
        cpu: bool,
        disk: bool,
        gpu: bool,
        fan: bool,
        detail: bool,
        memory: bool,
        connection: bool,
        traffic: bool,
    ) -> *mut c_char;
    fn panel_process(pid: i32, start: u64) -> u64;
    fn panel_icon(pid: i32, len: *mut usize) -> *mut u8;
    fn panel_prepare();
    fn panel_window(drag: bool, x: f64, y: f64);
}

// Window commands run on the GPUI main thread.
pub fn prepare_mac() {
    unsafe { panel_prepare() }
}
pub fn drag_mac() {
    unsafe { panel_window(true, 0., 0.) }
}
pub fn show_mac(line: &str) {
    let mut parts = line
        .split_whitespace()
        .skip(1)
        .filter_map(|v| v.parse::<f64>().ok());
    if let (Some(x), Some(y)) = (parts.next(), parts.next()) {
        unsafe { panel_window(false, x, y) }
    }
}
pub fn app_icon(pid: u32) -> Option<Arc<gpui::Image>> {
    let mut len = 0;
    // The bridge returns a malloc-owned PNG, outside its autorelease pool.
    unsafe {
        let data = panel_icon(pid as i32, &mut len);
        if data.is_null() {
            return None;
        }
        let bytes = std::slice::from_raw_parts(data, len).to_vec();
        libc::free(data.cast());
        Some(Arc::new(gpui::Image::from_bytes(
            gpui::ImageFormat::Png,
            bytes,
        )))
    }
}
pub fn can_end(pid: u32) -> Option<u64> {
    let start = unsafe { panel_process(pid as i32, 0) };
    (start != 0).then_some(start)
}
pub fn terminate(pid: u32, start: u64) -> Result<(), String> {
    if start != 0 && unsafe { panel_process(pid as i32, start) } == start {
        Ok(())
    } else {
        Err("应用已退出或无法结束".into())
    }
}
pub fn can_read_io(_: u32) -> bool {
    true
}
pub fn topology(count: usize) -> Vec<Vec<usize>> {
    (0..count).map(|i| vec![i]).collect()
}

#[derive(Default)]
pub struct Sensors {
    energy: Option<(f64, [Option<f64>; 2])>,
    traffic: Option<(Instant, BTreeMap<u32, Traffic>)>,
}

fn counters(v: &Value, keys: [&str; 2]) -> Counters {
    v.as_object()
        .into_iter()
        .flatten()
        .filter_map(|(name, row)| {
            Some((
                name.clone(),
                [row[keys[0]].as_u64()?, row[keys[1]].as_u64()?],
            ))
        })
        .collect()
}

impl Sensors {
    pub(super) fn sample(
        &mut self,
        s: &mut Sample,
        r: Request,
        now: Instant,
        cpu_time: &mut Option<[u64; 3]>,
        network: &mut Rates,
        disk: &mut Rates,
    ) {
        // The bridge shares its SMC connection and channel subscriptions
        // across calls, including concurrent sampler instances in tests.
        static SENSOR_LOCK: std::sync::Mutex<()> = std::sync::Mutex::new(());
        let data: Value = unsafe {
            let guard = SENSOR_LOCK.lock().unwrap();
            let ptr = panel_sample(
                !r.idle,
                !r.hidden[2],
                !r.hidden[0],
                !r.hidden[3],
                !r.hidden[4],
                !r.idle && !r.hidden[5],
                r.cpu,
                r.memory,
                r.connections,
                r.traffic,
            );
            drop(guard);
            if ptr.is_null() {
                return;
            }
            let parsed = serde_json::from_slice(CStr::from_ptr(ptr).to_bytes());
            libc::free(ptr.cast());
            let Ok(data) = parsed else { return };
            data
        };
        let num = |key: &str| data[key].as_f64().map(|v| v as f32);
        let cpu = &data["cpu"];
        if let (Some(a), Some(b), Some(c)) = (
            cpu["user"].as_u64(),
            cpu["system"].as_u64(),
            cpu["idle"].as_u64(),
        ) {
            update_cpu(cpu_time, Some([a, b, c]), s);
        }
        if let Some(name) = data["cpuName"].as_str() {
            s.cpu_name = name.into();
        }
        if let Some(freq) = num("cpuMHz") {
            s.ghz = freq / 1000.;
        }
        if let Some(types) = data["coreTypes"]
            .as_array()
            .filter(|v| v.len() == s.cores.len())
        {
            let mut order: Vec<_> = (0..types.len()).collect();
            order.sort_by_key(|&i| types[i] != "P");
            if types.iter().all(|kind| kind == "P" || kind == "E") {
                let count = types.iter().filter(|kind| **kind == "P").count();
                s.performance_cores = (count > 0 && count < types.len()).then_some(count);
            }
            s.groups = order
                .chunk_by(|&a, &b| types[a] == types[b])
                .map(|g| g.len())
                .collect();
            s.cores = order.iter().map(|&i| s.cores[i]).collect();
        }
        let mem = &data["memory"];
        if let Some(used) = mem["used"].as_u64() {
            s.used = used;
        }
        if let Some(total) = mem["total"].as_u64() {
            s.total = total;
        }
        s.cached = mem["breakdown"]["cached"].as_u64();
        s.wired = mem["breakdown"]["wired"].as_u64();
        s.compressed = mem["breakdown"]["compressed"].as_u64();
        s.hw.pressure = match data["pressure"].as_u64() {
            Some(1) => Some("正常"),
            Some(2) => Some("警告"),
            Some(3) => Some("严重"),
            _ => None,
        }
        .map(String::from);
        s.spec = memory_spec(
            data["memoryType"].as_str(),
            num("memoryMTs").map(|n| n as u32),
            num("memoryMHz").map(|n| n as u32),
        );
        if let Some(swap) = data["swap"].as_u64() {
            s.swap = swap;
        }
        s.free = data["free"].as_u64();
        s.disk_total = data["total"].as_u64();
        if data["disks"].is_object() {
            s.disk = disk.update(now, counters(&data["disks"], ["write", "read"]));
        }
        if data["network"].is_object() {
            let net = counters(&data["network"], ["rx", "tx"]);
            for (name, totals) in &net {
                let link = data["links"]
                    .as_array()
                    .and_then(|a| a.iter().find(|v| v["name"] == *name))
                    .unwrap_or(&Value::Null);
                let text = |key: &str| link[key].as_str().map(String::from);
                s.links.push(Link {
                    name: name.clone(),
                    totals: *totals,
                    kind: data["network"][name]["label"]
                        .as_str()
                        .unwrap_or("以太网")
                        .into(),
                    ssid: text("ssid"),
                    gateway: text("gateway"),
                    address: text("address").unwrap_or_default(),
                    signal: link["signal"].as_i64().map(|n| n as i32),
                    speed: link["speed"].as_f64().map(|n| n as f32),
                });
            }
            s.links
                .sort_by_key(|l| (l.gateway.is_none(), l.name.clone()));
            s.network = network.update(now, net);
        }
        s.hw.cpu_temp = num("cpuCelsius");
        s.hw.volts = num("cpuVolts");
        s.hw.gpu_temp = num("gpuCelsius");
        s.hw.gpu = num("gpu");
        s.hw.vram = data["gpuMemory"].as_u64();
        s.hw.fans = data["fans"]
            .as_array()
            .into_iter()
            .flatten()
            .enumerate()
            .filter_map(|(i, n)| Some((format!("风扇 {}", i + 1), n.as_f64()? as f32)))
            .collect();
        s.hw.fans.sort_by(|a, b| b.1.total_cmp(&a.1));
        let joules = ["cpuJoules", "gpuJoules"].map(|k| data[k].as_f64());
        if let Some(t) = data["energyTime"].as_f64() {
            if let Some((prev, before)) = self.energy.replace((t, joules))
                && t - prev >= 0.1
            {
                let watts = |i: usize| {
                    joules[i]
                        .zip(before[i])
                        .filter(|(a, b)| a >= b)
                        .map(|(a, b)| ((a - b) / (t - prev)) as f32)
                };
                s.hw.watts = watts(0);
                s.hw.gpu_watts = watts(1);
            }
        } else {
            self.energy = None;
        }
        if let Some(raw) = data["traffic"].as_str() {
            let rows = nettop(raw);
            if let Some((start, old)) = &self.traffic {
                let dt = (now - *start).as_secs_f32();
                for (&pid, row) in &rows {
                    if let Some(prev) = old.get(&pid).filter(|v| v.name == row.name && dt > 0.) {
                        let rates =
                            std::array::from_fn(|i| ((row.rates[i] - prev.rates[i]) / dt).max(0.));
                        if rates != [0.; 2] {
                            s.traffic.push(Traffic {
                                pid,
                                name: row.name.clone(),
                                rates,
                            });
                        }
                    }
                }
            }
            self.traffic = Some((now, rows));
        } else {
            self.traffic = None;
            s.traffic_error = r.traffic;
        }
    }
}

#[cfg(test)]
mod tests {
    #[test]
    fn live_sensor_units() {
        let mut sampler = crate::sampler::Sampler::default();
        let s = sampler.read(super::Request {
            cpu: true,
            ..Default::default()
        });
        assert_ne!(
            s.hw.gpu_temp,
            Some(4.608),
            "SMC offset without a GPU reading"
        );
        for (chip, value) in [("CPU", s.hw.cpu_temp), ("GPU", s.hw.gpu_temp)] {
            if let Some(celsius) = value {
                println!("{chip} {celsius:.1} °C");
                assert!(celsius > 0. && celsius < 150.);
            }
        }
    }
}
