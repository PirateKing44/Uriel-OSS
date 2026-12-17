//! Adapted from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
//! `fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159`:
//! `packages/host/open-in-app/src/icons.ts` (macOS bundle strategy only).
//!
//! Host icon extraction: the resolved bundle's `.icns` becomes a 128px PNG
//! (`plutil` + `sips`). Every failure resolves `None` and the icon route
//! answers 404, which the client renders as a generic glyph.

use std::path::{Path, PathBuf};
use std::time::Duration;

use super::resolver::HostProbe;

/// Extract one bundle's icon as a 128px PNG: read `CFBundleIconFile` from
/// Info.plist (`plutil` to JSON; the value may omit the .icns extension), fall
/// back to the first `Resources/*.icns`, then convert with `sips` through a
/// fresh temp directory that is removed afterwards.
pub async fn extract_bundle_icon_png(bundle: &Path, timeout: Duration, probe: &dyn HostProbe) -> Option<Vec<u8>> {
    let resources = bundle.join("Contents").join("Resources");
    let mut icon_file: Option<String> = None;
    let plist = bundle.join("Contents").join("Info.plist");
    let args = vec![
        "-convert".to_owned(),
        "json".to_owned(),
        "-o".to_owned(),
        "-".to_owned(),
        plist.to_string_lossy().into_owned(),
    ];
    if let Some(json) = probe.run("plutil", &args, timeout).await {
        // Malformed plutil JSON falls through to the Resources scan below.
        if let Ok(value) = serde_json::from_str::<serde_json::Value>(&json)
            && let Some(declared) = value.get("CFBundleIconFile").and_then(|v| v.as_str())
            && !declared.is_empty()
        {
            icon_file = Some(if declared.ends_with(".icns") {
                declared.to_owned()
            } else {
                format!("{declared}.icns")
            });
        }
    }
    if icon_file.is_none() {
        // A missing Resources directory means the bundle has no icon.
        let mut entries = tokio::fs::read_dir(&resources).await.ok()?;
        let mut names = Vec::new();
        while let Ok(Some(entry)) = entries.next_entry().await {
            if let Some(name) = entry.file_name().to_str() {
                names.push(name.to_owned());
            }
        }
        names.sort();
        icon_file = names.into_iter().find(|name| name.ends_with(".icns"));
    }
    let icon_file = icon_file?;
    // The plist value must be a bare file name: it is joined onto the bundle's Resources directory.
    if icon_file.contains('/') || icon_file.contains('\\') || icon_file.contains("..") {
        return None;
    }
    let icns = resources.join(icon_file);
    // Info.plist may declare an icon file that is not on disk.
    tokio::fs::metadata(&icns).await.ok()?;

    let work_dir = unique_temp_dir();
    tokio::fs::create_dir_all(&work_dir).await.ok()?;
    let result = convert_icns(&icns, &work_dir, timeout, probe).await;
    let _ = tokio::fs::remove_dir_all(&work_dir).await;
    result
}

async fn convert_icns(icns: &Path, work_dir: &Path, timeout: Duration, probe: &dyn HostProbe) -> Option<Vec<u8>> {
    let out_png = work_dir.join("icon.png");
    let args = vec![
        "-s".to_owned(),
        "format".to_owned(),
        "png".to_owned(),
        "-Z".to_owned(),
        "128".to_owned(),
        icns.to_string_lossy().into_owned(),
        "--out".to_owned(),
        out_png.to_string_lossy().into_owned(),
    ];
    probe.run("sips", &args, timeout).await?;
    // A sips run that exited 0 without writing the output file yields no icon.
    tokio::fs::read(&out_png).await.ok()
}

fn unique_temp_dir() -> PathBuf {
    use std::sync::atomic::{AtomicU64, Ordering};
    static COUNTER: AtomicU64 = AtomicU64::new(0);
    let sequence = COUNTER.fetch_add(1, Ordering::Relaxed);
    let nanos = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_nanos())
        .unwrap_or_default();
    std::env::temp_dir().join(format!("uriel-open-in-{}-{nanos}-{sequence}", std::process::id()))
}
