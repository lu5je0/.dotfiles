use crate::{
    sampler::{Sample, Throttle},
    *,
};
use std::collections::VecDeque;

#[derive(Clone, Copy, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
pub enum Card {
    Cpu,
    Memory,
    Network,
    Disk,
    Gpu,
    Fan,
}
use Card::*;

pub const ALL: [Card; 6] = [Cpu, Memory, Network, Disk, Gpu, Fan];

impl Card {
    pub fn name(self) -> &'static str {
        match self {
            Cpu => "CPU",
            Memory => "内存",
            Network => "网络",
            Disk => "磁盘",
            Gpu => "GPU",
            Fan => "风扇",
        }
    }
    pub fn icon(self) -> &'static str {
        match self {
            Cpu => "cpu",
            Memory => "memory",
            Network => "network",
            Disk => "disk",
            Gpu => "gpu",
            Fan => "fan",
        }
    }
    pub fn color(self) -> u32 {
        match self {
            Cpu => BLUE,
            Memory => MINT,
            Network => 0x73d5b4,
            Disk => 0xbda4ed,
            Gpu => 0x9cb7d6,
            Fan => 0x97caca,
        }
    }
    pub fn values(self, s: &Sample) -> Option<[f32; 2]> {
        let v = match self {
            Cpu => s.cpu,
            Memory => s.memory(),
            Network => return s.network,
            Disk => return s.disk,
            Gpu => s.hw.gpu?,
            Fan => s.hw.fans.first()?.1,
        };
        Some([v, 0.])
    }
    pub fn label(self, v: f32) -> String {
        match self {
            Network | Disk => rate(v),
            Fan => format!("{v:.0} RPM"),
            _ => format!("{v:.0}%"),
        }
    }
}

#[derive(serde::Serialize, serde::Deserialize)]
struct Readings {
    values: [Option<[f32; 2]>; 6],
    celsius: [Option<f32>; 2],
    #[serde(default, skip_serializing_if = "Option::is_none")]
    throttle: Option<Throttle>,
}

#[derive(Default)]
pub struct History {
    samples: VecDeque<(Instant, Readings)>,
    pressures: VecDeque<(Instant, f32)>,
    scale: std::cell::Cell<Option<(f32, Instant)>>,
}

impl Card {
    pub fn temperature(self, s: &Sample) -> Option<f32> {
        match self {
            Cpu if cfg!(target_os = "macos") => s.hw.cpu_temp,
            Cpu => s.hw.cpu_package,
            Gpu => s.hw.gpu_temp,
            _ => None,
        }
        .filter(|t| t.is_finite() && *t > 0. && *t < 150.)
    }
}

const MAX_GAP: Duration = Duration::from_secs(4);
const HISTORY_SPAN: Duration = Duration::from_secs(3600);

fn trim_history<T>(samples: &mut VecDeque<(Instant, T)>, now: Instant) {
    // Keep one preceding point to clip the one-hour view at its left edge.
    while samples
        .get(1)
        .is_some_and(|(t, _)| now.duration_since(*t) >= HISTORY_SPAN)
        || samples
            .front()
            .is_some_and(|(t, _)| now.duration_since(*t) > HISTORY_SPAN + MAX_GAP)
    {
        samples.pop_front();
    }
}

// Walk newest to oldest. Only interpolate the portion of a continuous line
// crossing the start of the window. A missing reading breaks the segment.
fn chart_window<const N: usize>(
    now: Instant,
    seconds: u32,
    samples: impl Iterator<Item = (Instant, Option<[f32; N]>)>,
    mut push: impl FnMut(f32, [f32; N], bool),
) {
    let span = Duration::from_secs(seconds.into());
    let mut previous: Option<(Duration, [f32; N])> = None;
    for (time, reading) in samples {
        let age = now.duration_since(time);
        if age > span {
            if let (Some((newer, a)), Some(b)) = (previous, reading)
                && newer < span
                && age - newer <= MAX_GAP
            {
                let fraction = (span - newer).as_secs_f32() / (age - newer).as_secs_f32();
                push(
                    0.,
                    std::array::from_fn(|i| a[i] + (b[i] - a[i]) * fraction),
                    false,
                );
            }
            break;
        }
        if let Some(value) = reading {
            let start = previous.is_none_or(|(newer, _)| age - newer > MAX_GAP);
            push((span - age).as_secs_f32() / seconds as f32, value, start);
        }
        previous = reading.map(|value| (age, value));
    }
}

impl History {
    pub fn seed(&self) -> String {
        let now = Instant::now();
        let points = self
            .samples
            .iter()
            .map(|(time, p)| ((now - *time).as_millis() as u64, p))
            .collect::<Vec<_>>();
        serde_json::to_string(&points).unwrap()
    }
    pub fn restore(&mut self, line: &str) {
        if let Ok(points) = serde_json::from_str::<Vec<(u64, Readings)>>(line) {
            let now = Instant::now();
            self.samples = points
                .into_iter()
                .filter_map(|(ms, p)| Some((now.checked_sub(Duration::from_millis(ms))?, p)))
                .collect();
        }
    }

    pub fn record(&mut self, s: &Sample, now: Instant) {
        if let Some(level) = &s.hw.pressure {
            self.pressures.push_back((
                now,
                match level.as_str() {
                    "严重" => 3.,
                    "警告" => 2.,
                    _ => 1.,
                },
            ));
        }
        trim_history(&mut self.pressures, now);
        self.samples.push_back((
            now,
            Readings {
                values: ALL.map(|card| card.values(s)),
                celsius: [Cpu.temperature(s), Gpu.temperature(s)],
                throttle: s.hw.throttle,
            },
        ));
        trim_history(&mut self.samples, now);
    }
    // Hover and core animations redraw between samples. Advance every chart
    // together only when a sample arrives, unless sampling has stalled.
    fn window_end(&self) -> Instant {
        let now = Instant::now();
        self.samples
            .back()
            .map(|(time, _)| *time)
            .filter(|time| now.duration_since(*time) <= MAX_GAP)
            .unwrap_or(now)
    }

    pub fn temperature(&self, card: Card, seconds: u32) -> TemperaturePlot {
        let now = self.window_end();
        let mut peak = 100_f32;
        let mut segments: Vec<Vec<(f32, f32)>> = Vec::new();
        let index = usize::from(card == Gpu);
        chart_window(
            now,
            seconds,
            self.samples
                .iter()
                .rev()
                .map(|(t, r)| (*t, r.celsius[index].map(|v| [v]))),
            |x, [v], start| {
                if start {
                    segments.push(Vec::new());
                }
                segments.last_mut().unwrap().push((x, v));
                peak = peak.max(v);
            },
        );
        TemperaturePlot {
            card,
            segments,
            max: (peak / 20.).ceil() * 20.,
        }
    }

    pub fn pressure(&self, seconds: u32) -> Plot {
        let mut points = Vec::new();
        chart_window(
            self.window_end(),
            seconds,
            self.pressures
                .iter()
                .rev()
                .map(|(t, v)| (*t, Some([*v, 0.]))),
            |x, v, _| points.push((x, v)),
        );
        Plot {
            card: Memory,
            throttle: None,
            max: 3.,
            points,
        }
    }
    pub fn extremes(&self, card: Card, seconds: u32) -> Option<(f32, f32)> {
        let now = self.window_end();
        self.samples
            .iter()
            .rev()
            .take_while(|(time, _)| {
                now.duration_since(*time) <= Duration::from_secs(seconds.into())
            })
            .filter_map(|(_, r)| r.values[card as usize])
            .map(|v| (v[0], v[0]))
            .reduce(|(low, high), (v, _)| (low.min(v), high.max(v)))
    }
    fn throttle(&self, seconds: u32) -> Option<ThrottlePlot> {
        let now = self.window_end();
        let span = Duration::from_secs(seconds.into());
        let visible = self
            .samples
            .iter()
            .rev()
            .take_while(|(t, _)| now.duration_since(*t) <= span);
        // An expired event just outside the viewport must not keep the overlay alive.
        let mut peak = 0_f32;
        let mut detected = false;
        for (_, reading) in visible.clone() {
            match reading.throttle {
                Some(Throttle::Percent(p)) => peak = peak.max(p),
                Some(Throttle::Event) => detected = true,
                None => {}
            }
        }
        if !detected && peak == 0. {
            return None;
        }
        let mut segments: Vec<Vec<(f32, f32)>> = Vec::new();
        let mut markers = Vec::new();
        let mut previous: Option<Instant> = None;
        for (time, reading) in visible {
            let x = (span - now.duration_since(*time)).as_secs_f32() / seconds as f32;
            match reading.throttle {
                Some(Throttle::Percent(p)) => {
                    if previous.is_none_or(|t| t.duration_since(*time) > MAX_GAP) {
                        segments.push(Vec::new());
                    }
                    segments.last_mut().unwrap().push((x, p / 100.));
                    previous = Some(*time);
                }
                other => {
                    if other == Some(Throttle::Event) {
                        markers.push(x);
                    }
                    previous = None;
                }
            }
        }
        Some(ThrottlePlot {
            peak,
            segments,
            markers,
        })
    }

    pub fn reset_scale(&self) {
        self.scale.set(None);
    }
    pub fn detail(&self, card: Card, seconds: u32) -> Plot {
        let mut plot = self.plot(card, seconds);
        if card == Cpu {
            plot.throttle = self.throttle(seconds);
        }
        if let Some((max, until)) = self.scale.get()
            && plot.max < max
            && Instant::now() < until
        {
            plot.max = max;
        } else {
            self.scale
                .set(Some((plot.max, Instant::now() + Duration::from_secs(5))));
        }
        plot
    }
    pub fn plot(&self, card: Card, seconds: u32) -> Plot {
        let mut points = Vec::new();
        chart_window(
            self.window_end(),
            seconds,
            self.samples
                .iter()
                .rev()
                .map(|(t, r)| (*t, r.values[card as usize])),
            |x, v, _| points.push((x, v)),
        );
        let peak = points
            .iter()
            .flat_map(|(_, v)| v)
            .fold(0f32, |a, &v| a.max(v));
        let max = match card {
            Cpu | Memory | Gpu => 100.,
            Fan => (peak / 400.).ceil().max(1.) * 400.,
            Network | Disk => {
                let step = (peak / 4.).max(1.);
                let power = 10f32.powf(step.log10().floor());
                let scale = [1., 1.5, 2., 2.5, 3., 4., 5., 6., 8., 10.]
                    .into_iter()
                    .find(|v| v * power >= step)
                    .unwrap_or(10.);
                4. * power * scale
            }
        };
        Plot {
            card,
            max,
            points,
            throttle: None,
        }
    }
}

fn paint_grid(b: Bounds<Pixels>, win: &mut Window) {
    for i in 0..5 {
        win.paint_quad(fill(
            Bounds::new(
                b.origin + point(px(0.), (b.size.height - px(1.)) * (i as f32 / 4.)),
                size(b.size.width, px(1.)),
            ),
            rgba(0xffffff18),
        ));
    }
}

fn paint_series(
    win: &mut Window,
    b: Bounds<Pixels>,
    samples: impl Iterator<Item = (f32, f32)>,
    color: u32,
    grid: bool,
) {
    let point_at = |(x, value): (f32, f32)| {
        b.origin
            + point(
                b.size.width * x,
                px(1.) + (b.size.height - px(2.)) * (1. - value.clamp(0., 1.)),
            )
    };
    let mut points = samples.map(point_at).peekable();
    let Some(first) = points.next() else { return };
    if points.peek().is_none() {
        let mut dot = fill(
            Bounds::new(first - point(px(1.5), px(1.5)), size(px(3.), px(3.))),
            rgb(color),
        );
        dot.corner_radii = px(1.5).into();
        win.paint_quad(dot);
        return;
    }
    let mut line = PathBuilder::stroke(px(if grid { 1.8 } else { 1.25 }));
    let mut area = PathBuilder::fill();
    let bottom = b.origin.y + b.size.height;
    line.move_to(first);
    area.move_to(point(first.x, bottom));
    area.line_to(first);
    let mut last = first;
    for p in points {
        line.line_to(p);
        area.line_to(p);
        last = p;
    }
    area.line_to(point(last.x, bottom));
    area.close();
    if let Ok(path) = area.build() {
        win.paint_path(path, rgba((color << 8) | 0x20));
    }
    if let Ok(path) = line.build() {
        win.paint_path(path, rgb(color));
    }
}

pub struct TemperaturePlot {
    card: Card,
    pub max: f32,
    segments: Vec<Vec<(f32, f32)>>,
}

impl TemperaturePlot {
    pub fn draw(self) -> impl IntoElement {
        canvas(
            |_, _, _| (),
            move |b, _, win, _| {
                paint_grid(b, win);
                for samples in self.segments {
                    paint_series(
                        win,
                        b,
                        samples.into_iter().map(|(x, v)| (x, v / self.max)),
                        self.card.color(),
                        true,
                    );
                }
            },
        )
        .size_full()
    }
}

pub const THERMAL_RED: u32 = 0xff8279;

struct ThrottlePlot {
    peak: f32,
    segments: Vec<Vec<(f32, f32)>>,
    markers: Vec<f32>,
}

pub struct Plot {
    throttle: Option<ThrottlePlot>,
    card: Card,
    pub max: f32,
    points: Vec<(f32, [f32; 2])>,
}

impl Plot {
    pub fn throttle_peak(&self) -> Option<f32> {
        self.throttle.as_ref().map(|plot| plot.peak)
    }
    pub fn draw(self, grid: bool) -> impl IntoElement {
        canvas(
            |_, _, _| (),
            move |b, _, win, _| {
                if grid {
                    paint_grid(b, win);
                }
                if self.points.len() < 2 && self.throttle.is_none() {
                    return;
                }
                let colors = [self.card.color(), 0x86b7ff];
                let n = if matches!(self.card, Network | Disk) {
                    2
                } else {
                    1
                };
                for (i, &color) in colors.iter().enumerate().take(n) {
                    paint_series(
                        win,
                        b,
                        self.points.iter().map(|(x, v)| (*x, v[i] / self.max)),
                        color,
                        grid,
                    );
                }
                if let Some(throttle) = self.throttle {
                    for points in throttle.segments {
                        paint_series(win, b, points.into_iter(), THERMAL_RED, true);
                    }
                    for x in throttle.markers {
                        paint_series(win, b, std::iter::once((x, 0.)), THERMAL_RED, true);
                    }
                }
            },
        )
        .size_full()
    }
}

// Keep small Apple Silicon groups centered instead of stretching eight
// bars to fill a chart sized for desktop CPUs with many more threads.
pub fn apple_group_width(count: usize, detail: bool) -> f32 {
    let (bar, gap) = if detail { (13., 6.) } else { (9., 4.) };
    (count as f32 * (bar + gap) - gap).max(0.)
}

pub fn cores(s: &Sample, old: &[f32], elapsed: f32) -> impl IntoElement {
    let groups = s.groups.clone();
    let apple = (cfg!(target_os = "macos") || s.performance_cores.is_some()) && s.cores.len() <= 12;
    let fraction = 1. - (1. - (elapsed / 0.24).min(1.)).powi(3);
    let values: Vec<f32> = s
        .cores
        .iter()
        .enumerate()
        .map(|(i, v)| {
            let prev = old.get(i).unwrap_or(v);
            prev + (v - prev) * fraction
        })
        .collect();
    canvas(
        |_, _, _| (),
        move |b, _, win, _| {
            if values.is_empty() {
                return;
            }
            let w: f32 = b.size.width.into();
            let h: f32 = b.size.height.into();
            let n = values.len() as f32;
            let detail = h > 30.;
            let gap = if apple {
                if detail { 6. } else { 4. }
            } else {
                (w / n * 0.22).min(2.)
            };
            let major = if apple && groups.len() == 2 {
                (if detail { 26. } else { 16. }) - gap
            } else if !apple && groups.iter().any(|g| *g > 1) {
                gap
            } else {
                0.
            };
            let spaces = gap * (n - 1.) + major * groups.len().saturating_sub(1) as f32;
            let mut bar = (w - spaces) / n;
            if apple {
                bar = bar.min(apple_group_width(1, detail));
            }
            let mut x = ((w - n * bar - spaces) / 2.).max(0.);
            let mut iter = values.iter();
            for count in groups {
                for v in iter.by_ref().take(count) {
                    let height = (h * v.clamp(0., 100.) / 100.).max(1.4);
                    for (dy, color) in [(h, 0x475361), (height, 0xa6cefc)] {
                        let mut q = fill(
                            Bounds::new(b.origin + point(px(x), px(h - dy)), size(px(bar), px(dy))),
                            rgb(color),
                        );
                        q.corner_radii = px(1.5).into();
                        win.paint_quad(q);
                    }
                    x += bar + gap;
                }
                x += major;
            }
        },
    )
    .size_full()
}

#[cfg(test)]
mod tests {
    use super::{Cpu, Duration, History, Instant, Network, Sample};
    #[test]
    fn small_core_groups_leave_room_on_both_sides() {
        assert_eq!(super::apple_group_width(4, false) * 2. + 16., 112.);
        assert_eq!(super::apple_group_width(4, true) * 2. + 26., 166.);
    }

    #[test]
    fn throttle_overlay_is_scoped_to_visible_cpu_events() {
        use super::{Gpu, Throttle::*};
        let mut history = History::default();
        let now = Instant::now();
        let mut s = Sample::default();
        for (age, value) in [(65, Percent(32.)), (59, Percent(0.)), (2, Percent(0.))] {
            s.hw.throttle = Some(value);
            history.record(&s, now - Duration::from_secs(age));
        }
        assert_eq!(history.detail(Cpu, 60).throttle_peak(), None);
        assert_eq!(history.detail(Cpu, 300).throttle_peak(), Some(32.));
        assert_eq!(history.detail(Gpu, 300).throttle_peak(), None);
        let mut restored = History::default();
        restored.restore(&history.seed());
        assert_eq!(restored.detail(Cpu, 300).throttle_peak(), Some(32.));
        s.hw.throttle = Some(Event);
        restored.record(&s, now);
        let plot = restored.detail(Cpu, 60).throttle.unwrap();
        assert_eq!(plot.peak, 0.);
        assert_eq!(plot.markers.len(), 1);
    }

    #[test]
    fn charts_advance_together_on_samples_instead_of_repaints() {
        let mut history = History::default();
        let now = Instant::now();
        let mut sample = Sample {
            network: Some([1., 2.]),
            ..Default::default()
        };
        sample.hw.pressure = Some("正常".into());
        sample.hw.gpu_temp = Some(47.);
        sample.hw.throttle = Some(super::Throttle::Percent(15.));
        history.record(&sample, now - Duration::from_secs(2));
        history.record(&sample, now - Duration::from_millis(900));
        for span in [60, 300, 3600] {
            let cpu = history.detail(Cpu, span);
            assert_eq!(cpu.points[0].0, 1.);
            assert_eq!(cpu.throttle.unwrap().segments[0][0].0, 1.);
            assert_eq!(history.temperature(super::Gpu, span).segments[0][0].0, 1.);
            assert_eq!(history.pressure(span).points[0].0, 1.);
            assert_eq!(history.plot(Network, span).points[0].0, 1.);
            assert_eq!(history.plot(Cpu, span).points, cpu.points);
        }

        sample.hw.gpu_temp = None;
        sample.hw.pressure = None;
        history.record(&sample, now);
        let cpu = history.plot(Cpu, 60);
        assert_eq!(cpu.points[0].0, 1.);
        assert!((cpu.points[1].0 - 0.985).abs() < 1e-6);
        // The right edge belongs to the latest sample, not the last valid
        // sensor value. A missing reading must still leave a gap.
        assert_eq!(
            history.temperature(super::Gpu, 60).segments[0][0].0,
            cpu.points[1].0
        );
        assert_eq!(history.pressure(60).points[0].0, cpu.points[1].0);
    }

    #[test]
    fn clip_at_the_window_edge_without_duplicating_real_samples() {
        let now = Instant::now();
        let at = |age| now - Duration::from_secs(age);
        for span in [60, 300, 3600] {
            let points = |samples: &[(u64, Option<[f32; 2]>)]| {
                let mut result = Vec::new();
                super::chart_window(
                    now,
                    span,
                    samples.iter().map(|(age, value)| (at(*age), *value)),
                    |x, v, _| result.push((x, v)),
                );
                result
            };
            let edge = u64::from(span);
            let a = (edge - 1, Some([10., 40.]));
            let b = (edge + 1, Some([30., 0.]));
            assert_eq!(points(&[a, b]).last(), Some(&(0., [20., 20.])));
            let exact = points(&[a, (edge, Some([12., 29.])), b]);
            assert_eq!(exact.len(), 2);
            assert_eq!(exact.last(), Some(&(0., [12., 29.])));
            assert_eq!(points(&[a, (edge, None), b]), points(&[a]));
            assert_eq!(points(&[a, (edge + 5, b.1)]), points(&[a]));
            assert!(points(&[a])[0].0 > 0.);
            assert!(points(&[b]).is_empty());
        }
    }

    #[test]
    fn one_hour_view_keeps_a_boundary_sample_out_of_extremes() {
        let mut history = History::default();
        let now = Instant::now();
        for (age, value) in [(3603, 80.), (3601, 50.), (3599, 20.), (0, 10.)] {
            let mut sample = Sample::default();
            sample.hw.gpu = Some(value);
            sample.hw.gpu_temp = Some(value);
            sample.hw.pressure = Some("正常".into());
            history.record(&sample, now - Duration::from_secs(age));
        }
        assert_eq!(history.samples.len(), 3);
        assert_eq!(history.plot(super::Gpu, 3600).points.last().unwrap().0, 0.);
        assert_eq!(
            history
                .temperature(super::Gpu, 3600)
                .segments
                .last()
                .unwrap()
                .last()
                .unwrap()
                .0,
            0.
        );
        assert_eq!(history.pressure(3600).points.last().unwrap().0, 0.);
        assert_eq!(history.extremes(super::Gpu, 3600), Some((10., 20.)));
    }

    #[test]
    fn common_axis_tracks_both_directions_and_expires() {
        let mut history = History::default();
        let sample = Sample {
            network: Some([500., 7100.]),
            ..Default::default()
        };
        history.record(&sample, Instant::now() - Duration::from_secs(100));
        assert_eq!(history.plot(Network, 60).max, 4.);
        assert_eq!(history.plot(Network, 300).max, 8000.);
        assert_eq!(history.plot(Cpu, 300).max, 100.);
    }

    #[test]
    fn temperature_history_survives_window_exit_and_skips_gaps() {
        let mut history = History::default();
        let now = Instant::now();
        for (age, temp) in [
            (70, Some(112.)),
            (11, Some(64.)),
            (9, None),
            (7, Some(59.)),
            (2, Some(52.)),
            (1, Some(51.)),
        ] {
            let mut sample = Sample::default();
            sample.hw.cpu_temp = temp;
            sample.hw.cpu_package = temp;
            sample.hw.gpu_temp = Some(38.);
            history.record(&sample, now - Duration::from_secs(age));
        }
        let mut restored = History::default();
        restored.restore(&history.seed());
        let short = restored.temperature(Cpu, 60);
        assert_eq!(short.max, 100.);
        assert_eq!(
            short.segments.iter().map(Vec::len).collect::<Vec<_>>(),
            [2, 1, 1]
        );
        assert_eq!(restored.temperature(Cpu, 300).max, 120.);
        let gpu = restored.temperature(super::Gpu, 60);
        assert_eq!(gpu.segments[0][0].1, 38.);
        assert_eq!(gpu.segments.len(), 2);
        assert_eq!(restored.plot(Cpu, 60).points.len(), 5);
    }

    #[cfg(target_os = "linux")]
    #[test]
    fn cpu_curve_requires_package_reading() {
        let mut sample = Sample::default();
        sample.hw.cpu_temp = Some(79.);
        assert_eq!(Cpu.temperature(&sample), None);
        sample.hw.cpu_package = Some(62.);
        assert_eq!(Cpu.temperature(&sample), Some(62.));
    }
}
