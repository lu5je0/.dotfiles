use std::{cell::RefCell, collections::HashMap, path::PathBuf};

type Apps = Vec<(Vec<u32>, String, PathBuf)>;
thread_local! {static APPS:RefCell<Apps>=RefCell::default();}

pub fn register(data: &str) {
    if let Ok(apps) = serde_json::from_str::<Apps>(data) {
        APPS.with(|v| v.replace(apps));
    }
}

pub fn title(name: &str, pid: u32) -> String {
    APPS.with(|apps| {
        apps.borrow()
            .iter()
            .find(|(pids, _, _)| pids.contains(&pid))
            .map(|(_, title, _)| title.clone())
    })
    .unwrap_or_else(|| name.to_owned())
}

#[cfg(target_os = "linux")]
pub fn lookup(name: &str, pid: u32) -> Option<PathBuf> {
    let path = APPS.with(|apps| {
        apps.borrow()
            .iter()
            .find(|(pids, title, _)| pids.contains(&pid) || title.eq_ignore_ascii_case(name))
            .map(|(_, _, path)| path.clone())
    });
    if path.is_some() {
        return path;
    }
    thread_local! {static ICONS:RefCell<HashMap<String,Option<PathBuf>>>=RefCell::default();}
    ICONS.with(|icons| {
        icons
            .borrow_mut()
            .entry(name.to_owned())
            .or_insert_with(|| find(name, pid))
            .clone()
    })
}

#[cfg(target_os = "linux")]
fn find(name: &str, _: u32) -> Option<PathBuf> {
    let icons = match name {
        "Google Chrome" => "google-chrome",
        "GNOME Shell" => return Some(
            "/run/current-system/sw/share/icons/Adwaita/symbolic/places/start-here-symbolic.svg"
                .into(),
        ),
        "fcitx5" => "org.fcitx.Fcitx5",
        "telegram-desktop" => "org.telegram.desktop",
        _ => name,
    };
    if icons.contains('/') {
        return None;
    }
    let xdg = std::env::var_os("XDG_DATA_DIRS").unwrap_or_default();
    for base in std::env::split_paths(&xdg)
        .filter(|p| !p.starts_with("/nix/store"))
        .chain([PathBuf::from("/run/current-system/sw/share")])
    {
        for size in ["32x32", "48x48", "64x64", "128x128", "scalable"] {
            let ext = if size == "scalable" { "svg" } else { "png" };
            let path = base.join(format!("icons/hicolor/{size}/apps/{icons}.{ext}"));
            if path.is_file() {
                return Some(path);
            }
        }
    }
    None
}

#[cfg(target_os = "macos")]
pub fn lookup(name: &str, pid: u32) -> Option<std::sync::Arc<gpui::Image>> {
    type Cache = HashMap<String, Option<std::sync::Arc<gpui::Image>>>;
    thread_local! {static ICONS:RefCell<Cache>=RefCell::default();}
    ICONS.with(|icons| {
        icons
            .borrow_mut()
            .entry(name.to_owned())
            .or_insert_with(|| crate::sampler::app_icon(pid))
            .clone()
    })
}
