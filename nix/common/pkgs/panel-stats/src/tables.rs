use super::*;

impl Panel {
    pub(super) fn save(&mut self) {
        self.save_error = self.prefs.save().is_err();
        if self.hosted && !self.save_error {
            host::send(serde_json::json!({"settings":true}));
        }
        self.wake();
    }
    pub(super) fn tabs(&self, cx: &mut Context<Self>) -> Div {
        row()
            .my(px(10.))
            .rounded(px(8.))
            .p(px(2.))
            .bg(rgb(0x202328))
            .children(
                ["连接信息", "进程流量"]
                    .into_iter()
                    .enumerate()
                    .map(|(i, title)| {
                        let selected = self.traffic == (i == 1);
                        button(title, selected)
                            .flex_1()
                            .h(px(26.))
                            .child(label(title, 12., if selected { BLUE } else { MUTED }))
                            .on_click(cx.listener(move |this, _, _, cx| {
                                this.traffic = i == 1;
                                this.read_sort = false;
                                this.stop_search();
                                this.filter.clear();
                                this.wake();
                                cx.notify();
                            }))
                    }),
            )
    }

    pub(super) fn links(&self) -> impl IntoElement {
        let mut list = col()
            .id("links")
            .flex_1()
            .min_h_0()
            .overflow_y_scroll()
            .gap(px(9.));
        if self.sample.links.is_empty() {
            list = list.child(label("没有活动的物理网卡", 12., MUTED));
        }
        for link in &self.sample.links {
            let wifi = link.kind == "Wi-Fi";
            let mut block = card_box().flex_none().child(
                row()
                    .h(px(23.))
                    .justify_between()
                    .child(strong(link.kind.clone(), 13.))
                    .child(label(link.name.clone(), 12., BLUE)),
            );
            if wifi {
                block = if cfg!(target_os = "macos") && link.ssid.is_none() {
                    block.child(
                        row()
                            .justify_between()
                            .h(px(25.))
                            .child(label("网络名称", 12., MUTED))
                            .child(
                                button("wifi", false)
                                    .child(label("授权定位以显示名称 ↗", 12., BLUE))
                                    .on_click(|_, _, _| {
                                        host::send(serde_json::json!({"action":"wifi"}))
                                    }),
                            ),
                    )
                } else {
                    block.child(pair(
                        "网络名称",
                        link.ssid.clone().unwrap_or_else(|| "–".into()),
                    ))
                };
            }
            let speed = link
                .speed
                .filter(|v| *v > 0.)
                .map(|v| {
                    if v >= 1000. {
                        format!("{:.2} Gbps", v / 1000.)
                    } else {
                        format!("{v} Mbps")
                    }
                })
                .unwrap_or_else(|| "–".into());
            block = block
                .child(pair("协商速率", speed))
                .child(pair(
                    "本机 IP",
                    if link.address.is_empty() {
                        "–".into()
                    } else {
                        link.address.clone()
                    },
                ))
                .child(pair(
                    "网关",
                    link.gateway.clone().unwrap_or_else(|| "–".into()),
                ));
            if wifi {
                block = block.child(pair(
                    "信号强度",
                    link.signal
                        .map(|v| format!("{v} dBm"))
                        .unwrap_or_else(|| "–".into()),
                ));
            }
            list = list.child(block.child(pair(
                "网卡累计",
                format!(
                    "↓ {}    ↑ {}",
                    bytes(link.totals[0] as f32),
                    bytes(link.totals[1] as f32)
                ),
            )));
        }
        list
    }

    pub(super) fn table(&self, net: bool, cx: &mut Context<Self>) -> Div {
        let filter = self.filter.committed().trim().to_lowercase();
        let col_index = usize::from(self.read_sort);
        let mut rows = if net {
            self.sample
                .traffic
                .iter()
                .map(|p| (&p.name, p.pid, Some(p.rates)))
                .collect::<Vec<_>>()
        } else {
            self.sample
                .processes
                .iter()
                .map(|p| (&p.name, p.pid, p.io))
                .collect()
        };
        rows.retain(|(name, pid, _)| {
            filter.is_empty()
                || name.to_lowercase().contains(&filter)
                || pid.to_string().contains(&filter)
                || crate::icons::title(name, *pid)
                    .to_lowercase()
                    .contains(&filter)
        });
        rows.sort_by(|a, b| {
            let score = |v: Option<[f32; 2]>| v.map_or(-1., |v| v[col_index]);
            score(b.2).total_cmp(&score(a.2)).then(a.1.cmp(&b.1))
        });
        let count = rows.len();
        let limit = 10;
        let title = if net {
            ["下载", "上传"]
        } else {
            ["写入", "读取"]
        };
        let input = row()
            .id("filter")
            .flex_1()
            .min_w_0()
            .gap(px(4.))
            .px(px(5.))
            .h(px(27.))
            .bg(rgb(0x363a40))
            .border_1()
            .border_color(rgb(if self.searching { BLUE } else { 0x363a40 }))
            .rounded(px(7.))
            .cursor_text()
            .child(icon("search", 13., MUTED))
            .child(self.search_text("进程或 PID", 11.5, cx))
            .when(!self.filter.is_empty(), |d| {
                d.child(
                    button("reset", false)
                        .size(px(16.))
                        .child(label("×", 13., WHITE))
                        .on_click(cx.listener(|this, _, _, cx| {
                            this.filter.clear();
                            cx.notify()
                        })),
                )
            })
            .on_click(cx.listener(|this, _, _, cx| {
                this.searching = true;
                cx.notify()
            }));
        let mut body = col().flex_1();
        if !net {
            let storage = self
                .sample
                .free
                .zip(self.sample.disk_total)
                .map(|(free, total)| {
                    format!(
                        "可用空间    {} / {}",
                        bytes(free as f32),
                        bytes(total as f32)
                    )
                })
                .unwrap_or_default();
            body = body.child(label(storage, 11.5, MUTED).my(px(9.)));
        }
        body = body.child(
            row()
                .gap(px(4.))
                .h(px(30.))
                .child(input)
                .child(label("PID", 11., DIM).w(px(73.)).text_left())
                .children(title.into_iter().enumerate().map(|(i, k)| {
                    button(k, col_index == i)
                        .w(px(73.))
                        .h(px(25.))
                        .child(label(
                            if col_index == i {
                                format!("{k} ↓")
                            } else {
                                k.to_owned()
                            },
                            12.,
                            if i == col_index { BLUE } else { MUTED },
                        ))
                        .on_click(cx.listener(move |this, _, _, cx| {
                            this.read_sort = i == 1;
                            cx.notify()
                        }))
                })),
        );
        let mut list = col().flex_1().mt(px(4.));
        for (name, pid, rates) in rows.into_iter().take(limit) {
            list = list.child(
                row()
                    .flex_1()
                    .max_h(px(31.))
                    .gap(px(4.))
                    .child(
                        label(crate::icons::title(name, pid), 12., WHITE)
                            .flex_1()
                            .min_w_0()
                            .truncate(),
                    )
                    .child(
                        label(
                            if pid > 0 {
                                format!("PID {pid}")
                            } else {
                                "–".into()
                            },
                            10.5,
                            DIM,
                        )
                        .w(px(73.))
                        .text_left(),
                    )
                    .children([0, 1].map(|i| {
                        label(
                            rates.map(|r| rate(r[i])).unwrap_or_else(|| "–".into()),
                            11.5,
                            MUTED,
                        )
                        .w(px(73.))
                        .text_right()
                    })),
            );
        }
        let note = if net && self.sample.traffic_error {
            "无法读取流量，请检查采集权限".into()
        } else if count == 0 && !filter.is_empty() {
            "没有匹配的进程".into()
        } else if count == 0 && net {
            "暂无进程流量".into()
        } else if count > limit {
            format!("前 {limit} / {count} 个进程")
        } else {
            format!("{count} 个进程")
        };
        body.child(list).child(label(note, 11., DIM).mt(px(4.)))
    }

    pub(super) fn process_icon(&self, p: &Process, cx: &mut Context<Self>) -> Div {
        let mut slot = row().relative().size(px(19.)).justify_center();
        let app = if p.name == "Panel Stats" {
            div().size(px(19.)).child(icon("rings", 19., BLUE))
        } else {
            match crate::icons::lookup(&p.name, p.pid) {
                #[cfg(target_os = "linux")]
                Some(path) if path.ends_with("start-here-symbolic.svg") => {
                    div().size(px(18.)).child(icon("gnome", 18., WHITE))
                }
                Some(path) => div().size(px(19.)).child(img(path).size_full()),
                None => row()
                    .justify_center()
                    .w(px(17.))
                    .h(px(14.))
                    .bg(rgb(0x414955))
                    .rounded(px(3.))
                    .child(label("›_", 10., MUTED)),
            }
        };
        if let Some(start) = p.start {
            let pid = p.pid;
            let name = p.name.clone();
            slot = slot
                .child(app.group_hover("process", |s| s.opacity(0.)))
                .child(
                    row()
                        .absolute()
                        .size_full()
                        .id(("stop", pid as usize))
                        .justify_center()
                        .cursor_pointer()
                        .opacity(0.)
                        .group_hover("process", |s| s.opacity(1.))
                        .hover(|s| s.bg(rgb(0x64444c)).rounded_full())
                        .child(icon("end", 17., 0xffaba7))
                        .on_click(cx.listener(move |this, _, _, cx| {
                            this.confirm = Some((pid, start, name.clone()));
                            this.stop_search();
                            cx.notify();
                        })),
                );
        } else {
            slot = slot.child(app);
        }
        slot
    }

    pub(super) fn prompt(&self, cx: &mut Context<Self>) -> Div {
        let title = self
            .confirm
            .as_ref()
            .map(|(pid, _, name)| format!("结束 {name}（PID {pid}）？"))
            .unwrap_or_else(|| "无法结束进程".into());
        let mut actions = row().justify_end().gap(px(10.)).child(
            button("cancel", false)
                .px(px(12.))
                .h(px(30.))
                .child(label(
                    if self.error.is_some() {
                        "知道了"
                    } else {
                        "取消"
                    },
                    13.,
                    MUTED,
                ))
                .on_click(cx.listener(|this, _, _, cx| {
                    this.confirm = None;
                    this.error = None;
                    cx.notify()
                })),
        );
        if let Some((pid, start, _)) = self.confirm {
            actions = actions.child(
                button("confirm", true)
                    .px(px(12.))
                    .h(px(30.))
                    .child(label("结束进程", 13., 0xffaba7))
                    .on_click(cx.listener(move |this, _, _, cx| {
                        this.error = sampler::terminate(pid, start).err();
                        this.confirm = None;
                        this.wake();
                        cx.notify();
                    })),
            );
        }
        row()
            .absolute()
            .inset_0()
            .size_full()
            .bg(rgba(0x080a0ea8))
            .justify_center()
            .occlude()
            .child(
                card_box()
                    .w(px(308.))
                    .gap(px(14.))
                    .p(px(16.))
                    .child(strong(title, 14.).truncate())
                    .child(
                        label(
                            self.error
                                .clone()
                                .unwrap_or_else(|| "未保存的更改可能会丢失。".to_string()),
                            12.,
                            MUTED,
                        )
                        .truncate(),
                    )
                    .child(actions),
            )
    }
}
