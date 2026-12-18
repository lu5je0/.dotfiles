// The native tray owns placement, focus and the lifetime of this one window.
// Only small commands and ring readings cross the pipes.
use super::*;
use std::io::{self, BufRead, Write};

pub fn send(event: serde_json::Value) {
    let _ = writeln!(io::stdout().lock(), "{event}");
}

fn ring(percent: f32, radius: f32, white: bool) -> serde_json::Value {
    let stops = [
        (
            0.,
            if white {
                [0., 157., 105.]
            } else {
                [60., 222., 134.]
            },
        ),
        (
            30.,
            if white {
                [37., 185., 83.]
            } else {
                [98., 227., 104.]
            },
        ),
        (60., [255., 218., 85.]),
        (75., [255., 152., 61.]),
        (90., [255., 83., 78.]),
    ];
    let p = percent.clamp(0., 100.);
    let mut color = stops[4].1;
    for s in stops.windows(2) {
        if p <= s[1].0 {
            let t = (p - s[0].0) / (s[1].0 - s[0].0);
            color = std::array::from_fn(|i| (s[0].1[i] * (1. - t) + s[1].1[i] * t).round());
            break;
        }
    }
    let turn = std::f32::consts::TAU;
    let sweep = if p >= 100. {
        turn
    } else {
        (turn - 2.2 / radius) * p / 100.
    };
    serde_json::json!({"radius":radius,"sweep":sweep,"color":color})
}

pub fn rings(sample: &Sample, white: bool) -> serde_json::Value {
    let cpu = sample.cpu.round();
    let memory = sample.memory().round();
    serde_json::json!({
        "cpu":cpu,"memory":memory,"theme":if white{"white"}else{"dark"},
        "rings":[ring(cpu,6.85,white),ring(memory,3.55,white)]
    })
}

impl Panel {
    pub fn dismiss(&mut self, cx: &mut Context<Self>) {
        if !self.hosted {
            cx.quit();
            return;
        }
        if self.visible {
            send(serde_json::json!({"hide":true}));
        }
        self.visible = false;
    }

    pub fn commands(&self, window: &Window, cx: &mut Context<Self>) {
        let (tx, rx) = async_channel::bounded(16);
        std::thread::spawn(move || {
            for line in io::stdin()
                .lock()
                .lines()
                .map_while(std::result::Result::ok)
            {
                if tx.send_blocking(line).is_err() {
                    break;
                }
            }
        });
        cx.spawn_in(window, async move |this, cx| {
            while let Ok(command) = rx.recv().await {
                if this
                    .update_in(cx, |panel, window, cx| {
                        if let Some(data) = command.strip_prefix("apps ") {
                            crate::icons::register(data);
                            cx.notify();
                        } else if let Some(data) = command.strip_prefix("login ") {
                            panel.login = data == "1";
                            cx.notify();
                        } else if command.starts_with('[') {
                            panel.history.restore(&command);
                        } else if command.starts_with('{') {
                            if let Ok(sample) = serde_json::from_str(&command) {
                                panel.accept(sample, cx);
                            }
                        } else if command.starts_with("show") {
                            panel.visible = true;
                            panel.pinned = false;
                            panel.query.clear();
                            panel.navigate(Page::Home);
                            cx.notify();
                            panel.focus.focus(window);
                            #[cfg(target_os = "macos")]
                            sampler::show_mac(&command);
                        }
                    })
                    .is_err()
                {
                    return;
                }
            }
            let _ = cx.update(|_, cx| cx.quit());
        })
        .detach();
    }
}
#[cfg(test)]
mod tests {
    #[test]
    fn rings_change_theme_at_low_load_and_close_at_full_load() {
        let ring = |load, light| super::ring(load, 6.85, light);
        assert_ne!(ring(10., false), ring(10., true));
        assert_eq!(ring(60., false), ring(60., true));
        assert_eq!(ring(90., false)["color"], ring(100., false)["color"]);
        assert_eq!(ring(0., false)["sweep"], 0.);
        assert!((ring(100., true)["sweep"].as_f64().unwrap() - std::f64::consts::TAU).abs() < 1e-5);
    }
}
