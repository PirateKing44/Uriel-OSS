//! HEIC / HEIF photos (what an iPhone takes) turned into JPEG on the host.
//!
//! Model providers and Hermes's prompt attachments take png, jpeg, gif and
//! webp images, not HEIC, so a HEIC upload is converted at the point it would
//! leave as an image: Hermes staging (`aionui-hermes`) and native image prompt
//! blocks (`aionui-ai-agent`). The uploaded file itself stays HEIC on disk.
//!
//! The conversion runs macOS `sips` through the spawn [`Builder`] in a private
//! scratch folder that is always removed. It fails closed: anything other than
//! JPEG bytes out is an error, and callers fall back to sending a path.

use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::Duration;

use crate::Builder;

/// macOS's scriptable image tool, present on every Mac.
pub const SIPS: &str = "/usr/bin/sips";

/// How long one conversion may take.
pub const CONVERT_TIMEOUT: Duration = Duration::from_secs(30);

#[derive(Debug, thiserror::Error, PartialEq, Eq)]
pub enum HeifError {
    #[error("HEIC conversion timed out")]
    Timeout,
    #[error("could not convert the HEIC photo: {0}")]
    Failed(&'static str),
}

/// `image/heic` or `image/heif` when the bytes are an ISO-BMFF `ftyp` box
/// (size, `ftyp`, major brand, minor version, compatible brands) naming a HEIF
/// image brand. The scan stays inside the declared box. AV1-coded brands
/// (AVIF) are left out: AVIF is not HEIC and is not converted here. Same brand
/// sets as Hermes's own sniffer (hermes-agent `tools/vision_tools_image_prep.py`).
pub fn sniff(bytes: &[u8]) -> Option<&'static str> {
    if bytes.len() < 12 || &bytes[4..8] != b"ftyp" {
        return None;
    }
    let declared = u32::from_be_bytes([bytes[0], bytes[1], bytes[2], bytes[3]]) as usize;
    let end = if declared < 16 { 12 } else { declared.min(bytes.len()) };
    let mut brands = vec![&bytes[8..12]];
    let mut at = 16;
    while at + 4 <= end {
        brands.push(&bytes[at..at + 4]);
        at += 4;
    }
    let has = |set: &[&[u8; 4]]| brands.iter().any(|brand| set.iter().any(|b| *brand == b.as_slice()));
    if has(&[b"avif", b"avis", b"av01"]) {
        None
    } else if has(&[b"heic", b"heix", b"heim", b"heis", b"hevc", b"hevx"]) {
        Some("image/heic")
    } else if has(&[b"mif1", b"msf1"]) {
        Some("image/heif")
    } else {
        None
    }
}

/// `image/heic`, `image/heif` (and their sequence forms), case-insensitive.
pub fn is_heif_mime(mime: &str) -> bool {
    matches!(
        mime.to_ascii_lowercase().as_str(),
        "image/heic" | "image/heif" | "image/heic-sequence" | "image/heif-sequence"
    )
}

/// Convert HEIC/HEIF bytes to JPEG (quality 90). `max_pixels` caps the long
/// edge, keeping the aspect ratio, for callers with a size budget; `None`
/// keeps the full resolution.
pub async fn to_jpeg(bytes: &[u8], max_pixels: Option<u32>) -> Result<Vec<u8>, HeifError> {
    to_jpeg_under(&std::env::temp_dir(), bytes, max_pixels).await
}

async fn to_jpeg_under(parent: &Path, bytes: &[u8], max_pixels: Option<u32>) -> Result<Vec<u8>, HeifError> {
    let dir = scratch_dir(parent)?;
    let result = convert_in(&dir, bytes, max_pixels).await;
    let _ = tokio::fs::remove_dir_all(&dir).await;
    result
}

async fn convert_in(dir: &Path, bytes: &[u8], max_pixels: Option<u32>) -> Result<Vec<u8>, HeifError> {
    let input = dir.join("in.heic");
    let output = dir.join("out.jpg");
    write_private(&input, bytes)?;
    let mut builder = Builder::clean_cli(SIPS);
    builder.args(["-s", "format", "jpeg", "-s", "formatOptions", "90"]);
    if let Some(max) = max_pixels {
        builder.arg("-Z").arg(max.to_string());
    }
    builder.arg(&input).arg("--out").arg(&output);
    let finished = tokio::time::timeout(CONVERT_TIMEOUT, builder.output())
        .await
        .map_err(|_| HeifError::Timeout)?
        .map_err(|_| HeifError::Failed("sips could not be run"))?;
    if !finished.status.success() {
        tracing::warn!(
            exit = finished.status.code().unwrap_or(-1),
            "heif: HEIC to JPEG conversion failed"
        );
        return Err(HeifError::Failed("sips refused the image"));
    }
    let jpeg = tokio::fs::read(&output)
        .await
        .map_err(|_| HeifError::Failed("no output"))?;
    if !jpeg.starts_with(&[0xFF, 0xD8, 0xFF]) {
        return Err(HeifError::Failed("the output is not JPEG"));
    }
    Ok(jpeg)
}

/// A fresh folder under `parent`, private to this user on Unix.
fn scratch_dir(parent: &Path) -> Result<PathBuf, HeifError> {
    static NEXT: AtomicU64 = AtomicU64::new(0);
    let nanos = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_nanos())
        .unwrap_or(0);
    let dir = parent.join(format!(
        "aionui-heic-{}-{nanos}-{}",
        std::process::id(),
        NEXT.fetch_add(1, Ordering::Relaxed)
    ));
    let mut builder = std::fs::DirBuilder::new();
    #[cfg(unix)]
    {
        use std::os::unix::fs::DirBuilderExt;
        builder.mode(0o700);
    }
    builder
        .create(&dir)
        .map_err(|_| HeifError::Failed("no scratch folder"))?;
    Ok(dir)
}

fn write_private(path: &Path, bytes: &[u8]) -> Result<(), HeifError> {
    use std::io::Write;
    let mut options = std::fs::OpenOptions::new();
    options.write(true).create_new(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    let mut file = options
        .open(path)
        .map_err(|_| HeifError::Failed("could not stage the input"))?;
    file.write_all(bytes)
        .map_err(|_| HeifError::Failed("could not stage the input"))
}

/// A real HEIC made with `sips` from a tiny PNG, for tests in any crate
/// (macOS only). `None` when `sips` cannot write HEIC here.
pub async fn sample_heic_for_tests() -> Option<Vec<u8>> {
    let dir = scratch_dir(&std::env::temp_dir()).ok()?;
    let png = dir.join("in.png");
    let heic = dir.join("out.heic");
    let made = async {
        std::fs::write(&png, TINY_PNG).ok()?;
        let mut builder = Builder::clean_cli(SIPS);
        builder.args(["-s", "format", "heic"]).arg(&png).arg("--out").arg(&heic);
        let finished = builder.output().await.ok()?;
        if !finished.status.success() {
            return None;
        }
        std::fs::read(&heic).ok()
    }
    .await;
    let _ = std::fs::remove_dir_all(&dir);
    made
}

/// A valid 4x3 RGB PNG (with real CRCs).
const TINY_PNG: &[u8] = &[
    0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0x00, 0x00, 0x00, 0x0d, 0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00,
    0x04, 0x00, 0x00, 0x00, 0x03, 0x08, 0x02, 0x00, 0x00, 0x00, 0x3b, 0x96, 0x39, 0x91, 0x00, 0x00, 0x00, 0x25, 0x49,
    0x44, 0x41, 0x54, 0x78, 0x9c, 0x0d, 0xc7, 0x41, 0x01, 0x00, 0x30, 0x0c, 0x84, 0x30, 0x34, 0xa1, 0xe9, 0x84, 0xa0,
    0xa2, 0x7a, 0xb7, 0xfc, 0x02, 0x24, 0x8d, 0x8e, 0xc0, 0xb4, 0xd9, 0xf9, 0xb3, 0x5c, 0x5b, 0xb7, 0x1e, 0xc7, 0xd3,
    0x0b, 0xdd, 0xde, 0x01, 0x76, 0x6c, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4e, 0x44, 0xae, 0x42, 0x60, 0x82,
];

#[cfg(test)]
mod tests {
    use super::*;

    /// An `ftyp` box: size, `ftyp`, major brand, minor version, compatible brands.
    fn ftyp(major: &[u8; 4], compatible: &[&[u8; 4]]) -> Vec<u8> {
        let size = 16 + 4 * compatible.len() as u32;
        let mut out = size.to_be_bytes().to_vec();
        out.extend_from_slice(b"ftyp");
        out.extend_from_slice(major);
        out.extend_from_slice(&[0, 0, 0, 0]);
        for brand in compatible {
            out.extend_from_slice(*brand);
        }
        out.extend_from_slice(b"\0\0\0\x08meta");
        out
    }

    #[test]
    fn heic_and_heif_brands_are_recognised_and_avif_and_video_are_not() {
        assert_eq!(sniff(&ftyp(b"heic", &[b"mif1", b"heic"])), Some("image/heic"));
        assert_eq!(sniff(&ftyp(b"mif1", &[b"heic"])), Some("image/heic"));
        assert_eq!(sniff(&ftyp(b"mif1", &[b"miaf"])), Some("image/heif"));
        assert_eq!(sniff(&ftyp(b"avif", &[b"mif1"])), None);
        assert_eq!(sniff(&ftyp(b"isom", &[b"mp41"])), None);
        let mut outside = ftyp(b"isom", &[]);
        outside.extend_from_slice(b"heic");
        assert_eq!(sniff(&outside), None, "brands past the declared box are not read");
        assert_eq!(sniff(b"\0\0\0\x18ftyp"), None, "truncated");
        assert_eq!(sniff(b"\xFF\xD8\xFF\xE0"), None);
    }

    #[test]
    fn heif_mimes_are_matched_case_insensitively() {
        assert!(is_heif_mime("image/heic"));
        assert!(is_heif_mime("IMAGE/HEIF"));
        assert!(is_heif_mime("image/heic-sequence"));
        assert!(!is_heif_mime("image/jpeg"));
        assert!(!is_heif_mime("image/avif"));
    }

    #[cfg(target_os = "macos")]
    #[tokio::test]
    async fn a_real_heic_becomes_jpeg_and_the_scratch_folder_is_removed() {
        let heic = sample_heic_for_tests().await.expect("sips writes HEIC on macOS");
        assert_eq!(sniff(&heic), Some("image/heic"));
        let parent = tempfile::tempdir().unwrap();
        let jpeg = to_jpeg_under(parent.path(), &heic, Some(2)).await.unwrap();
        assert!(jpeg.starts_with(&[0xFF, 0xD8, 0xFF]));
        assert_eq!(
            std::fs::read_dir(parent.path()).unwrap().count(),
            0,
            "no scratch folder is left behind"
        );
    }

    #[cfg(target_os = "macos")]
    #[tokio::test]
    async fn bytes_that_only_look_like_heic_fail_closed_and_clean_up() {
        let parent = tempfile::tempdir().unwrap();
        assert_eq!(
            to_jpeg_under(parent.path(), &ftyp(b"heic", &[b"mif1"]), None).await,
            Err(HeifError::Failed("sips refused the image"))
        );
        assert_eq!(std::fs::read_dir(parent.path()).unwrap().count(), 0);
    }
}
