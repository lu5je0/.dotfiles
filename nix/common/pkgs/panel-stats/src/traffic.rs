use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Traffic {
    pub pid: u32,
    pub name: String,
    pub rates: [f32; 2],
}

pub fn aggregate(rows: &mut BTreeMap<u32, Traffic>, row: Traffic) {
    let target = rows.entry(row.pid).or_insert_with(|| Traffic {
        pid: row.pid,
        name: row.name,
        rates: [0.; 2],
    });
    for (v, rate) in target.rates.iter_mut().zip(row.rates) {
        *v += rate;
    }
}

#[cfg(target_os = "linux")]
mod linux {
    use super::*;
    use std::{
        io::{BufRead, BufReader},
        process::{Child, Command, Stdio},
        sync::{Arc, Mutex},
    };

    pub fn parse(line: &str) -> Option<Traffic> {
        let mut fields = line.split_whitespace().rev();
        let down = fields.next()?.parse::<f32>().ok()? * 1024.;
        let up = fields.next()?.parse::<f32>().ok()? * 1024.;
        if !down.is_finite() || !up.is_finite() || down + up <= 0. {
            return None;
        }
        let name = fields
            .collect::<Vec<_>>()
            .into_iter()
            .rev()
            .collect::<Vec<_>>()
            .join(" ");
        let mut parts = name.rsplitn(3, '/');
        parts.next()?.parse::<u32>().ok()?;
        let pid = parts.next()?.parse().ok()?;
        let name = if pid == 0 {
            "未归属"
        } else {
            parts.next()?.rsplit('/').next()?
        };
        Some(Traffic {
            pid,
            name: name.to_owned(),
            rates: [down, up],
        })
    }

    pub struct Watcher {
        proc: Child,
        rows: Arc<Mutex<Vec<Traffic>>>,
    }

    impl Watcher {
        pub fn start() -> std::io::Result<Self> {
            let mut proc = Command::new("/run/wrappers/bin/nethogs")
                .args(["-t", "-C", "-b", "-d", "1"])
                .stdin(Stdio::null())
                .stdout(Stdio::piped())
                .stderr(Stdio::null())
                .spawn()?;
            let output = proc.stdout.take().unwrap();
            let rows = Arc::new(Mutex::new(Vec::new()));
            let latest = rows.clone();
            std::thread::spawn(move || {
                let mut batch = BTreeMap::new();
                for line in BufReader::new(output).lines().map_while(Result::ok) {
                    if line.trim_start().starts_with("Refreshing") {
                        *latest.lock().unwrap() =
                            std::mem::take(&mut batch).into_values().collect();
                    } else if let Some(row) = parse(&line) {
                        aggregate(&mut batch, row);
                    }
                }
            });
            Ok(Self { proc, rows })
        }
        pub fn sample(&mut self) -> Option<Vec<Traffic>> {
            if self.proc.try_wait().ok()?.is_some() {
                return None;
            }
            Some(self.rows.lock().ok()?.clone())
        }
    }
    impl Drop for Watcher {
        fn drop(&mut self) {
            let _ = self.proc.kill();
            let _ = self.proc.wait();
        }
    }
}

#[cfg(target_os = "linux")]
pub use linux::Watcher;

#[cfg(any(target_os = "macos", test))]
pub fn nettop(text: &str) -> BTreeMap<u32, Traffic> {
    let mut rows = BTreeMap::new();
    for line in text.lines() {
        let Some((name, bytes)) = line.trim().rsplit_once('.') else {
            continue;
        };
        let mut fields = bytes.split(',');
        let (Some(pid), Some(down), Some(up)) = (fields.next(), fields.next(), fields.next())
        else {
            continue;
        };
        let (Ok(pid), Ok(down), Ok(up)) = (pid.parse(), down.parse(), up.parse()) else {
            continue;
        };
        let name = name
            .split_once(',')
            .filter(|(prefix, _)| {
                prefix
                    .chars()
                    .all(|v| v.is_ascii_digit() || v == ':' || v == '.')
            })
            .map_or(name, |(_, n)| n);
        aggregate(
            &mut rows,
            Traffic {
                pid,
                name: name.to_string(),
                rates: [down, up],
            },
        );
    }
    rows
}

#[cfg(test)]
mod tests {
    #[cfg(target_os = "linux")]
    #[test]
    fn both_directions_and_process_names() {
        let row = super::linux::parse("/opt/My App/31/1000 1 0.5").unwrap();
        assert_eq!(row.name, "My App");
        assert_eq!(row.rates, [512., 1024.]);
    }
    #[test]
    fn nettop_sums_duplicate_pids() {
        let rows = super::nettop(",a.b, c.111,900,20,\n,a.b, c.111,10,4,");
        assert_eq!(rows[&111].name, "a.b, c");
        assert_eq!(rows[&111].rates, [910., 24.]);
    }
}
