#[path = "tables.rs"]
mod tables;
use super::*;
use Card::*;
use sampler::Process;

const PROCESS_ROW_HEIGHT: f32 = 32.;

fn row() -> Div {
    div().flex().items_center()
}
fn col() -> Div {
    div().flex().flex_col()
}
fn label(text: impl Into<SharedString>, size: f32, color: u32) -> Div {
    div()
        .text_size(px(size))
        .line_height(px(size + 5.))
        .text_color(rgb(color))
        .whitespace_nowrap()
        .child(text.into())
}
fn chart_ticks(card: Card, height: f32, max: f32, format: impl Fn(f32) -> String) -> Div {
    col()
        .h(px(height + 14.))
        .justify_between()
        .items_end()
        // Align the usage and temperature plots on the same time axis.
        .when(matches!(card, Cpu | Gpu), |axis| {
            axis.w(px(36.)).flex_none()
        })
        .children(
            (0..5)
                .rev()
                .map(|i| label(format(max * i as f32 / 4.), 10.5, DIM)),
        )
}
fn strong(text: impl Into<SharedString>, size: f32) -> Div {
    label(text, size, WHITE).font_weight(FontWeight::SEMIBOLD)
}
fn icon(name: &'static str, size: f32, color: u32) -> Svg {
    svg()
        .path(name)
        .size(px(size))
        .flex_none()
        .text_color(rgb(color))
}
fn button(id: &'static str, active: bool) -> Stateful<Div> {
    row()
        .justify_center()
        .id(id)
        .rounded(px(6.))
        .cursor_pointer()
        .when(active, |b| b.bg(rgb(0x3a4654)))
        .hover(|b| b.bg(rgb(0x46515e)))
}
fn bar(ratio: f32, height: f32, color: u32) -> Div {
    div()
        .w_full()
        .h(px(height))
        .bg(rgba(0xb9cce526))
        .rounded(px(height / 2.))
        .child(
            div()
                .h_full()
                .w(relative(ratio.clamp(0., 1.)))
                .rounded(px(height / 2.))
                .bg(rgb(color)),
        )
}
fn reading(v: Option<f32>, unit: &str) -> String {
    v.map(|v| {
        if unit == "W" && v < 40. {
            format!("{v:.1} {unit}")
        } else {
            format!("{v:.0} {unit}")
        }
    })
    .unwrap_or_else(|| "–".into())
}
fn pair(title: impl Into<SharedString>, detail: impl Into<SharedString>) -> Div {
    row()
        .w_full()
        .h(px(29.))
        .justify_between()
        .child(label(title, 12., MUTED))
        .child(label(detail, 12., WHITE))
}
fn card_box() -> Div {
    col()
        .rounded(px(11.))
        .bg(rgb(SURFACE))
        .px(px(12.))
        .py(px(9.))
}

impl Panel {
    pub fn navigate(&mut self, page: Page) {
        self.stop_search();
        self.page = page;
        self.history.reset_scale();
        self.traffic = false;
        self.filter.clear();
        self.confirm = None;
        self.error = None;
        self.wake();
        self.read_sort = false;
    }

    fn header(&self, cx: &mut Context<Self>) -> Div {
        let title = match self.page {
            Page::Home => "系统监控",
            Page::Settings => "设置",
            Page::Detail(c) => c.name(),
        };
        let pinned = self.pinned;
        let tool = |id, active, glyph| {
            button(id, active).size(px(27.)).flex_none().child(icon(
                glyph,
                17.,
                if active { BLUE } else { MUTED },
            ))
        };
        row()
            .w_full()
            .h(px(42.))
            .mb(px(9.))
            .flex_none()
            .gap(px(5.))
            .when_else(
                self.page == Page::Home,
                |d| d.child(icon("rings", 26., BLUE)),
                |d| {
                    d.child(
                        button("back", false)
                            .size(px(26.))
                            .child(icon("back", 18., MUTED))
                            .on_click(cx.listener(|this, _, _, cx| {
                                this.navigate(Page::Home);
                                cx.notify()
                            })),
                    )
                },
            )
            .child(strong(title, 16.).ml(px(3.)))
            .child(div().flex_1().h_full())
            .child(
                tool("pin", pinned, if pinned { "pin-fill" } else { "pin" }).on_click(cx.listener(
                    |this, _, _, cx| {
                        this.pinned = !this.pinned;
                        cx.notify()
                    },
                )),
            )
            .child(
                tool("settings", self.page == Page::Settings, "settings").on_click(cx.listener(
                    |this, _, _, cx| {
                        this.navigate(if this.page == Page::Settings {
                            Page::Home
                        } else {
                            Page::Settings
                        });
                        cx.notify()
                    },
                )),
            )
            .child(
                tool("close", false, "close")
                    .on_click(cx.listener(|this, _, _, cx| this.dismiss(cx))),
            )
    }

    fn metric(&self, card: Card) -> String {
        let s = &self.sample;
        match card {
            Cpu if s.ghz > 0. => format!("{:.0}% · {:.2} GHz", s.cpu, s.ghz),
            Network => s
                .links
                .first()
                .map(|l| l.kind.clone())
                .unwrap_or_else(|| "离线".into()),
            Disk => s
                .disk
                .map(|v| rate(v[0] + v[1]))
                .unwrap_or_else(|| "–".into()),
            _ => card
                .values(s)
                .map(|v| card.label(v[0]))
                .unwrap_or_else(|| "–".into()),
        }
    }

    fn caption(&self, card: Card) -> Div {
        let s = &self.sample;
        let hw = &s.hw;
        let info = |text: String| label(text, 11.5, MUTED);
        let base = row().w_full().h(px(16.)).justify_between();
        match card {
            Cpu => base
                .child(info(reading(hw.cpu_temp, "°C")))
                .child(info(reading(hw.watts, "W"))),
            Memory => base.child(info(format!(
                "{:.1} / {:.1} GiB",
                s.used as f64 / 1073741824.,
                s.total as f64 / 1073741824.
            ))),
            Network => base.children(["↓", "↑"].into_iter().enumerate().map(|(i, arrow)| {
                let v = s.network.map(|v| rate(v[i])).unwrap_or_else(|| "–".into());
                label(
                    format!("{arrow} {v}"),
                    11.,
                    if i == 0 { MINT } else { BLUE },
                )
            })),
            Disk => base.child(info(
                s.free
                    .map(|n| format!("可用 {}", bytes(n as f32)))
                    .unwrap_or_else(|| "可用 –".into()),
            )),
            Gpu => base
                .child(info(reading(hw.gpu_temp, "°C")).flex_1())
                .child(
                    info(
                        hw.vram
                            .map(|n| bytes(n as f32))
                            .unwrap_or_else(|| "–".into()),
                    )
                    .text_center()
                    .flex_none(),
                )
                .child(info(reading(hw.gpu_watts, "W")).flex_1().text_right()),
            Fan => base.child(info(
                hw.fans
                    .first()
                    .map(|(n, _)| n.clone())
                    .unwrap_or_else(|| "暂无转速读数".into()),
            )),
        }
    }

    fn tile(&self, card: Card, cx: &mut Context<Self>) -> Stateful<Div> {
        let s = &self.sample;
        let title = self.metric(card);
        let font_size = 12.5;
        let plot = row().w_full().h(px(24.));
        let plot = match card {
            Cpu => plot.child(chart::cores(
                s,
                &self.previous,
                self.updated.elapsed().as_secs_f32(),
            )),
            Memory | Gpu => plot.child(bar(
                card.values(s).map_or(0., |v| v[0]) / 100.,
                5.,
                card.color(),
            )),
            _ => plot.child(self.history.plot(card, 60).draw(false)),
        };
        col()
            .id(card.icon())
            .w(px(170.))
            .h(px(84.))
            .flex_none()
            .justify_between()
            .rounded(px(11.))
            .bg(rgb(match card {
                Cpu => 0x303b4b,
                Memory => 0x2e3e3e,
                _ => SURFACE,
            }))
            .px(px(10.))
            .py(px(8.))
            .cursor_pointer()
            .hover(|d| d.bg(rgb(0x414b58)))
            .child(
                row()
                    .h(px(20.))
                    .gap(px(5.))
                    .child(icon(
                        card.icon(),
                        15.,
                        if matches!(card, Cpu | Memory) {
                            card.color()
                        } else {
                            MUTED
                        },
                    ))
                    .child(strong(card.name(), 13.))
                    .child(div().flex_1())
                    .child(strong(title, font_size)),
            )
            .child(plot)
            .child(self.caption(card))
            .on_click(cx.listener(move |this, _, _, cx| {
                this.navigate(Page::Detail(card));
                cx.notify()
            }))
    }

    fn controls(&self, cx: &mut Context<Self>) -> Div {
        row()
            .gap(px(9.))
            .h(px(30.))
            .w_full()
            .mt(px(12.))
            .mb(px(6.))
            .flex_none()
            .child(
                row()
                    .id("search")
                    .flex_1()
                    .min_w_0()
                    .h_full()
                    .gap(px(8.))
                    .px(px(9.))
                    .bg(rgb(0x363a40))
                    .border_1()
                    .border_color(rgb(if self.searching { BLUE } else { 0x363a40 }))
                    .rounded(px(8.))
                    .cursor_text()
                    .child(icon("search", 14., MUTED))
                    .child(self.search_text("搜索进程或 PID", 12., cx))
                    .when(self.searching || !self.query.is_empty(), |d| {
                        d.child(
                            button("clear", false)
                                .size(px(18.))
                                .child(label("×", 15., MUTED))
                                .on_click(cx.listener(|this, _, _, cx| {
                                    cx.stop_propagation();
                                    this.query.clear();
                                    this.stop_search();
                                    cx.notify()
                                })),
                        )
                    })
                    .on_click(cx.listener(|this, _, _, cx| {
                        this.searching = true;
                        cx.notify()
                    })),
            )
            .child(row().bg(rgb(0x212429)).p(px(2.)).rounded(px(8.)).children(
                ["CPU", "内存"].into_iter().enumerate().map(|(i, name)| {
                    let active = self.memory_sort == (i == 1);
                    button(name, active)
                        .w(px(53.))
                        .h(px(26.))
                        .child(label(
                            if active {
                                format!("{name} ↓")
                            } else {
                                name.to_string()
                            },
                            12.,
                            if active { BLUE } else { MUTED },
                        ))
                        .on_click(cx.listener(move |this, _, _, cx| {
                            this.stop_search();
                            this.memory_sort = i == 1;
                            cx.notify()
                        }))
                }),
            ))
    }

    fn process_list(&self, sort: Card, limit: usize, cx: &mut Context<Self>) -> Div {
        let memory = sort == Memory;
        let key = |p: &Process| if memory { p.memory as f32 } else { p.cpu };
        let query = if self.page == Page::Home {
            self.query.committed().to_lowercase()
        } else {
            String::new()
        };
        let mut items: Vec<_> = self
            .sample
            .processes
            .iter()
            .filter(|p| {
                query.is_empty()
                    || p.name.to_lowercase().contains(&query)
                    || p.pid.to_string().contains(&query)
                    || crate::icons::title(&p.name, p.pid)
                        .to_lowercase()
                        .contains(&query)
            })
            .collect();
        items.sort_by(|a, b| key(b).total_cmp(&key(a)).then(a.pid.cmp(&b.pid)));
        let peak = items.first().map_or(1., |p| key(p)).max(0.001);
        // Anchor full lists to the same footer on the overview and detail pages.
        let mut list = col()
            .flex_1()
            .w_full()
            .when(items.len() >= limit, |d| d.justify_end());
        if items.is_empty() {
            list = list.child(
                label(
                    if query.is_empty() {
                        "正在读取进程…"
                    } else {
                        "没有匹配的进程"
                    },
                    12.,
                    DIM,
                )
                .mt(px(12.))
                .text_center(),
            );
        }
        for p in items.into_iter().take(limit) {
            let value = if memory {
                bytes(p.memory as f32)
            } else {
                format!("{:.1}%", p.cpu)
            };
            list = list.child(
                row()
                    .group("process")
                    .flex_none()
                    .h(px(PROCESS_ROW_HEIGHT))
                    .gap(px(8.))
                    .child(self.process_icon(p, cx))
                    .child(
                        label(crate::icons::title(&p.name, p.pid), 12.5, WHITE)
                            .flex_1()
                            .min_w_0()
                            .truncate(),
                    )
                    .child(
                        label(format!("PID {}", p.pid), 10.5, DIM)
                            .w(px(74.))
                            .flex_none()
                            .text_left(),
                    )
                    .child(div().w(px(47.)).child(bar(
                        key(p) / peak,
                        3.,
                        if memory { MINT } else { 0x91b4d7 },
                    )))
                    .child(
                        strong(value, 12.)
                            .w(px(if memory { 71. } else { 54. }))
                            .text_right(),
                    ),
            );
        }
        list
    }

    fn footer(&self) -> Div {
        row()
            .mt(px(8.))
            .h(px(34.))
            .border_t_1()
            .border_color(rgb(0x41464e))
            .pt(px(6.))
            .justify_between()
            .child(label(
                format!("{} 个进程", self.sample.processes.len()),
                11.5,
                DIM,
            ))
            .child(
                button("system-monitor", false)
                    .h(px(24.))
                    .child(label(
                        if cfg!(target_os = "macos") {
                            "活动监视器 ↗"
                        } else {
                            "系统监视器 ↗"
                        },
                        12.,
                        BLUE,
                    ))
                    .on_click(|_, _, _| host::send(serde_json::json!({"action":"monitor"}))),
            )
    }

    fn home(&self, cx: &mut Context<Self>) -> Div {
        let cards = ALL
            .into_iter()
            .filter(|c| !self.prefs.hidden.contains(c))
            .collect::<Vec<_>>();
        let mut body = col().flex_1();
        if !cards.is_empty() {
            body = body.child(
                col()
                    .w_full()
                    .gap(px(8.))
                    .children(cards.chunks(2).map(|pair| {
                        row()
                            .gap(px(8.))
                            .children(pair.iter().map(|&c| self.tile(c, cx)))
                    })),
            );
        }
        if !self.prefs.hide_processes {
            // Each card row takes 84 px with an 8 px gap between rows.
            let card_rows = cards.len().div_ceil(2);
            let grid = card_rows * 84 + card_rows.saturating_sub(1) * 8;
            let rows = (494 - grid) / PROCESS_ROW_HEIGHT as usize;
            body = body
                .child(self.controls(cx))
                .child(self.process_list(if self.memory_sort { Memory } else { Cpu }, rows, cx))
                .child(self.footer());
        } else if cards.is_empty() {
            body = body.child(
                label("在设置中选择要显示的项目", 13., MUTED)
                    .text_center()
                    .mt(px(12.)),
            );
        }
        body
    }
    fn chart(&self, card: Card, cx: &mut Context<Self>) -> Div {
        let plot = self.history.detail(card, self.seconds);
        let max = plot.max;
        let range = row().p(px(2.)).bg(rgb(0x25292e)).rounded(px(7.)).children(
            [(60, "1 分"), (300, "5 分"), (3600, "1 时")]
                .into_iter()
                .map(|(sec, name)| {
                    let active = self.seconds == sec;
                    button(name, active)
                        .h(px(24.))
                        .w(px(43.))
                        .child(label(name, 11., if active { BLUE } else { MUTED }))
                        .on_click(cx.listener(move |this, _, _, cx| {
                            this.seconds = sec;
                            this.history.reset_scale();
                            cx.notify()
                        }))
                }),
        );
        let mut legend = row().justify_between().h(px(19.));
        if matches!(card, Network | Disk) {
            let names = if card == Network {
                ["下载", "上传"]
            } else {
                ["写入", "读取"]
            };
            for (i, name) in names.iter().enumerate() {
                let v = card
                    .values(&self.sample)
                    .map(|v| rate(v[i]))
                    .unwrap_or_else(|| "–".into());
                legend = legend.child(label(
                    format!("{name}  {v}"),
                    12.,
                    if i == 0 { card.color() } else { BLUE },
                ));
            }
        } else if card == Cpu {
            let split = self
                .sample
                .cpu_split
                .map(|[user, sys]| format!("用户  {user:.0}%    系统  {sys:.0}%"))
                .unwrap_or_default();
            legend = legend.child(label(split, 11.5, MUTED)).child(label(
                format!("功率  {}", reading(self.sample.hw.watts, "W")),
                11.5,
                MUTED,
            ));
        } else if card == Gpu {
            let hw = &self.sample.hw;
            let vram = hw
                .vram
                .map(|v| bytes(v as f32))
                .unwrap_or_else(|| "–".into());
            legend = legend
                .child(label(format!("显存  {vram}"), 11.5, MUTED))
                .child(label(
                    format!("功率  {}", reading(hw.gpu_watts, "W")),
                    11.5,
                    MUTED,
                ));
        } else {
            legend = self.caption(card);
        }
        let top = if card == Cpu {
            format!("{:.0}%", self.sample.cpu)
        } else {
            self.metric(card)
        };
        let throttle = plot.throttle_peak().map(|peak| {
            let percent = |v: f32| {
                if v > 0. && v < 1. {
                    "<1%".to_string()
                } else {
                    format!("{v:.0}%")
                }
            };
            let current = match self.sample.hw.throttle {
                Some(sampler::Throttle::Percent(p)) => percent(p),
                Some(sampler::Throttle::Event) => "已触发".into(),
                None => "–".into(),
            };
            row()
                .h(px(18.))
                .gap(px(6.))
                .child(div().w(px(13.)).h(px(2.)).bg(rgb(BLUE)))
                .child(label("CPU 使用率", 11., MUTED))
                .child(
                    div()
                        .ml(px(6.))
                        .w(px(13.))
                        .h(px(2.))
                        .bg(rgb(chart::THERMAL_RED)),
                )
                .child(label(format!("热降频 {current}"), 11., chart::THERMAL_RED))
                .child(div().flex_1())
                .child(label(
                    if peak > 0. {
                        format!("峰值 {}", percent(peak))
                    } else {
                        "检测到热降频".into()
                    },
                    11.,
                    chart::THERMAL_RED,
                ))
        });
        let height = if throttle.is_some() { 85. } else { 112. };
        let ticks = chart_ticks(card, height, max, |value| card.label(value));
        card_box()
            .gap(px(9.))
            .child(
                row()
                    .justify_between()
                    .child(
                        row()
                            .gap(px(8.))
                            .when(matches!(card, Cpu | Gpu), |d| {
                                d.child(strong("使用率", 13.))
                            })
                            .child(strong(top, 19.)),
                    )
                    .child(range),
            )
            .children(throttle)
            .child(
                row()
                    .gap(px(9.))
                    .child(ticks)
                    .child(div().flex_1().h(px(height)).child(plot.draw(true))),
            )
            .child(legend)
    }

    fn temperature_chart(&self, card: Card) -> Div {
        let title = match card {
            Cpu if cfg!(target_os = "macos") => "CPU 平均温度",
            Cpu => "CPU 封装温度",
            Gpu => "GPU 温度",
            _ => unreachable!(),
        };
        let current = reading(card.temperature(&self.sample), "°C");
        let plot = self.history.temperature(card, self.seconds);
        let ticks = chart_ticks(card, 92., plot.max, |value| format!("{value:.0}°C"));
        card_box()
            .flex_none()
            .gap(px(8.))
            .child(
                row()
                    .justify_between()
                    .h(px(24.))
                    .child(strong(title, 13.))
                    .child(strong(current, 17.)),
            )
            .child(
                row()
                    .gap(px(9.))
                    .child(ticks)
                    .child(div().flex_1().h(px(92.)).child(plot.draw())),
            )
    }

    fn cpu_detail(&self, cx: &mut Context<Self>) -> Div {
        let s = &self.sample;
        let model = s
            .cpu_name
            .split(" Gen ")
            .last()
            .unwrap_or(&s.cpu_name)
            .to_owned();
        let mut cpu = row()
            .justify_between()
            .h(px(26.))
            .child(strong(model, 12.5).truncate().flex_1().min_w_0());
        let split = s
            .performance_cores
            .filter(|&p| p > 0 && p < s.cores.len() && s.cores.len() <= 12);
        if split.is_some()
            && let Some(volts) = s.hw.volts
        {
            cpu = cpu.child(label(format!("{volts:.3} V"), 11., MUTED).mr(px(12.)));
        }
        if s.ghz > 0. {
            cpu = cpu.child(label(format!("{:.2} GHz", s.ghz), 12., BLUE));
        }
        let caption = if let Some(p) = split {
            let e = s.cores.len() - p;
            row()
                .h(px(20.))
                .justify_center()
                .gap(px(26.))
                .child(
                    label(format!("{p} 个性能核"), 11., MUTED)
                        .w(px(chart::apple_group_width(p, true)))
                        .text_center(),
                )
                .child(
                    label(format!("{e} 个能效核"), 11., MUTED)
                        .w(px(chart::apple_group_width(e, true)))
                        .text_center(),
                )
        } else {
            row()
                .h(px(20.))
                .justify_between()
                .child(label(format!("{} 个逻辑核心", s.cores.len()), 11., MUTED))
                .children(
                    s.hw.volts
                        .map(|v| label(format!("核心电压  {v:.3} V"), 11., MUTED)),
                )
        };
        let cores = card_box()
            .flex_none()
            .child(cpu)
            .child(div().h(px(41.)).my(px(4.)).child(chart::cores(
                s,
                &self.previous,
                self.updated.elapsed().as_secs_f32(),
            )))
            .child(caption);

        let rows = 6;
        let scroll = col()
            .id("cpu-detail")
            .w_full()
            .flex_1()
            .min_h_0()
            .overflow_y_scroll()
            .child(cores)
            .child(self.chart(Cpu, cx).flex_none().mt(px(10.)))
            .child(self.temperature_chart(Cpu).mt(px(10.)))
            .child(
                self.process_list(Cpu, rows, cx)
                    .flex_none()
                    .h(px(PROCESS_ROW_HEIGHT * rows as f32))
                    .mt(px(9.)),
            )
            .child(self.footer().flex_none());
        col().flex_1().min_h_0().child(scroll)
    }

    fn detail(&self, card: Card, cx: &mut Context<Self>) -> Div {
        let s = &self.sample;
        if card == Cpu {
            return self.cpu_detail(cx);
        }
        let mut body = col().flex_1().child(self.chart(card, cx));
        match card {
            Cpu => unreachable!(),
            Memory => {
                let mut info = card_box().mt(px(10.));
                // macOS returns the hardware profile and pressure after the first frame.
                if cfg!(target_os = "macos") || !s.spec.is_empty() {
                    let spec = if s.spec.is_empty() {
                        label("–", 12., DIM)
                    } else {
                        strong(s.spec.clone(), 12.)
                    };
                    info = info.child(spec.h(px(17.)).flex_none().mb(px(3.)).truncate());
                }
                if let Some((wired, compressed)) = s.wired.zip(s.compressed) {
                    info = info.child(
                        row()
                            .h(px(22.))
                            .justify_between()
                            .child(label(
                                format!(
                                    "应用 {}",
                                    bytes(s.used.saturating_sub(wired + compressed) as f32)
                                ),
                                11.,
                                MUTED,
                            ))
                            .child(label(format!("联动 {}", bytes(wired as f32)), 11., MUTED))
                            .child(label(
                                format!("压缩 {}", bytes(compressed as f32)),
                                11.,
                                MUTED,
                            )),
                    );
                } else {
                    info = info.child(
                        pair("可用内存", bytes(s.total.saturating_sub(s.used) as f32)).h(px(22.)),
                    );
                }
                info = info.child(
                    row()
                        .h(px(22.))
                        .justify_between()
                        .child(label(
                            format!(
                                "文件缓存  {}",
                                s.cached
                                    .map(|v| bytes(v as f32))
                                    .unwrap_or_else(|| "–".into())
                            ),
                            11.5,
                            MUTED,
                        ))
                        .child(label(
                            format!("交换空间  {}", bytes(s.swap as f32)),
                            11.5,
                            MUTED,
                        )),
                );
                if cfg!(target_os = "macos") || s.hw.pressure.is_some() {
                    let level = s.hw.pressure.as_deref().unwrap_or("–");
                    info = info.child(
                        row()
                            .gap(px(10.))
                            .h(px(24.))
                            .flex_none()
                            .child(label(format!("内存压力  {level}"), 11.5, MUTED))
                            .child(
                                div()
                                    .flex_1()
                                    .h(px(20.))
                                    .child(self.history.pressure(self.seconds).draw(false)),
                            ),
                    );
                }
                let rows = if cfg!(target_os = "linux") { 7 } else { 6 };
                body = body
                    .child(info)
                    .child(self.process_list(card, rows, cx).mt(px(9.)))
                    .child(self.footer());
            }
            Network => {
                body = body.child(self.tabs(cx));
                body = if self.traffic {
                    body.child(self.table(true, cx))
                } else {
                    body.child(self.links())
                };
            }
            Disk => body = body.child(self.table(false, cx)),
            Gpu => body = body.child(self.temperature_chart(Gpu).mt(px(10.))),
            Fan => {
                if s.hw.fans.is_empty() {
                    body = body.child(label("未检测到可读取的风扇传感器", 12., DIM).mt(px(18.)));
                } else {
                    body = body.child(
                        card_box().mt(px(12.)).children(
                            s.hw.fans
                                .iter()
                                .take(12)
                                .map(|(name, v)| pair(name.clone(), card.label(*v))),
                        ),
                    );
                }
            }
        }
        if matches!(card, Gpu | Fan)
            && let Some((min, max)) = self.history.extremes(card, self.seconds)
        {
            body = body.child(
                card_box()
                    .mt(px(10.))
                    .child(pair(
                        if card == Gpu {
                            "最低使用率"
                        } else {
                            "最低"
                        },
                        card.label(min),
                    ))
                    .child(pair(
                        if card == Gpu {
                            "最高使用率"
                        } else {
                            "最高"
                        },
                        card.label(max),
                    )),
            );
        }
        body
    }

    fn settings(&self, cx: &mut Context<Self>) -> Div {
        let choices = ALL.into_iter().map(Some).chain([None]).map(|card| {
            let enabled = card.map_or(!self.prefs.hide_processes, |c| {
                !self.prefs.hidden.contains(&c)
            });
            let id = card.map_or("processes", Card::icon);
            row()
                .id(id)
                .w_full()
                .h(px(46.))
                .cursor_pointer()
                .gap(px(10.))
                .rounded(px(7.))
                .px(px(6.))
                .hover(|s| s.bg(rgb(0x40454d)))
                .child(icon(id, 17., MUTED))
                .child(label(card.map_or("进程列表", Card::name), 13., WHITE).flex_1())
                .child(
                    row()
                        .w(px(34.))
                        .h(px(20.))
                        .p(px(3.))
                        .rounded_full()
                        .bg(rgb(if enabled { BLUE } else { 0x626973 }))
                        .when(enabled, |d| d.justify_end())
                        .child(div().rounded_full().size(px(14.)).bg(rgb(if enabled {
                            0x203346
                        } else {
                            WHITE
                        }))),
                )
                .on_click(cx.listener(move |this, _, _, cx| {
                    match card {
                        Some(c) if enabled => this.prefs.hidden.push(c),
                        Some(c) => this.prefs.hidden.retain(|v| *v != c),
                        None => this.prefs.hide_processes = enabled,
                    }
                    this.save();
                    cx.notify()
                }))
        });
        let theme = row()
            .h(px(35.))
            .gap(px(4.))
            .child(label("状态栏主题", 13., WHITE).flex_1())
            .children(
                ["深底", "浅底"]
                    .into_iter()
                    .enumerate()
                    .map(|(index, name)| {
                        let active = self.prefs.light == (index == 1);
                        button(name, active)
                            .w(px(58.))
                            .h(px(27.))
                            .child(label(name, 12., if active { BLUE } else { MUTED }))
                            .on_click(cx.listener(move |this, _, _, cx| {
                                this.prefs.light = index == 1;
                                this.save();
                                cx.notify();
                            }))
                    }),
            );
        let general = card_box()
            .child(theme)
            .when(cfg!(target_os = "macos"), |d| {
                let login = button("login", self.login)
                    .w(px(56.))
                    .h(px(25.))
                    .child(label(
                        if self.login { "已开启" } else { "已关闭" },
                        12.,
                        BLUE,
                    ))
                    .on_click(cx.listener(|this, _, _, cx| {
                        this.login = !this.login;
                        host::send(serde_json::json!({"action":"login","enabled":this.login}));
                        cx.notify()
                    }));
                d.child(
                    row()
                        .h(px(38.))
                        .justify_between()
                        .child(label("登录时启动", 13., WHITE))
                        .child(login),
                )
            });
        col()
            .flex_1()
            .gap(px(10.))
            .child(strong("显示项目", 13.))
            .child(card_box().children(choices))
            .child(strong("通用", 13.).mt(px(6.)))
            .child(general)
            .when(self.save_error, |d| {
                d.child(label("设置保存失败", 11.5, 0xffaba7))
            })
            .when(cfg!(target_os = "macos"), |d| {
                let quit = button("quit-monitor", false)
                    .px(px(10.))
                    .h(px(28.))
                    .child(label("退出监控", 12., 0xffaba7))
                    .on_click(cx.listener(|this, _, _, cx| {
                        if this.hosted {
                            host::send(serde_json::json!({"action":"quit"}));
                        } else {
                            cx.quit();
                        }
                    }));
                d.child(div().flex_1())
                    .child(row().justify_end().child(quit))
            })
    }

    fn key(&mut self, e: &KeyDownEvent, _: &mut Window, cx: &mut Context<Self>) {
        let k = &e.keystroke;
        if self.searching && self.field().marked.is_some() {
            if k.key == "escape" {
                self.field().cancel();
                cx.notify();
            }
            return;
        }
        match k.key.as_str() {
            "escape" if self.confirm.is_some() || self.error.is_some() => {
                self.confirm = None;
                self.error = None;
            }
            "v" if self.searching && (k.modifiers.control || k.modifiers.platform) => {
                if let Some(text) = cx.read_from_clipboard().and_then(|item| item.text()) {
                    self.field().replace(None, &text, false, None);
                }
            }
            "escape" if self.searching => {
                self.field().clear();
                self.stop_search();
            }
            "escape" if self.page != Page::Home => self.navigate(Page::Home),
            "escape" => self.dismiss(cx),
            "backspace" if self.searching => self.field().backspace(),
            "enter" if self.searching => self.stop_search(),
            _ => return,
        }
        cx.stop_propagation();
        cx.notify()
    }
}

impl Render for Panel {
    fn render(&mut self, _window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let panel = col();
        // With the Linux system alias GPUI discards the OpenType feature list.
        #[cfg(target_os = "linux")]
        let panel = panel.font_family("Adwaita Sans");
        let mut panel = panel;
        // Use tabular figures without changing the system font for labels and units.
        static DIGITS: std::sync::LazyLock<FontFeatures> = std::sync::LazyLock::new(|| {
            FontFeatures(std::sync::Arc::new(vec![("tnum".into(), 1)]))
        });
        panel
            .text_style()
            .get_or_insert_with(Default::default)
            .font_features = Some(DIGITS.clone());
        panel
            .relative()
            .size_full()
            .border_1()
            .border_color(rgb(0x515862))
            .rounded(px(14.))
            .bg(rgb(0x282b30))
            .px(px(13.))
            .pt(px(7.))
            .pb(px(10.))
            .text_color(rgb(WHITE))
            .overflow_hidden()
            .track_focus(&self.focus)
            .on_key_down(cx.listener(Self::key))
            .child(self.header(cx))
            .when(self.pinned, |d| {
                d.child(
                    row()
                        .absolute()
                        .top(px(0.))
                        .left(px((WIDTH - 116.) / 2.))
                        .w(px(116.))
                        .h(px(16.))
                        .justify_center()
                        .cursor_move()
                        .child(div().w(px(38.)).h(px(4.)).rounded_full().bg(rgb(0x888f99)))
                        .on_mouse_down(MouseButton::Left, |_, _window, _| {
                            #[cfg(target_os = "macos")]
                            sampler::drag_mac();
                            #[cfg(not(target_os = "macos"))]
                            _window.start_window_move();
                        }),
                )
            })
            .child(match self.page {
                Page::Home => self.home(cx),
                Page::Detail(card) => self.detail(card, cx),
                Page::Settings => self.settings(cx),
            })
            .when(self.confirm.is_some() || self.error.is_some(), |d| {
                d.child(self.prompt(cx))
            })
    }
}
