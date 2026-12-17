//! Files a person attaches in Uriel, staged on the host for the next message.
//!
//! Images go where Hermes's contract says submissions must stage them: directly
//! in the profile's `cache/images/` as PNG, JPEG, GIF or WebP, passed as
//! `prompt.submit` `attachments: [{path, mime}]`; Hermes copies the bytes into
//! its own immutable store at admission (`website/docs/developer-guide/
//! gateway-internals.md` §"Shared authority prompt attachments"). Hermes refuses
//! any other image type there (verified: hermes-agent
//! `gateway/session_ingress_media.py` `_ATTACHMENT_MIMES`, `admit_attachments`
//! raises `invalid_params`), so a HEIC or HEIF photo, which is what an iPhone
//! sends, is accepted here and turned into JPEG on the host
//! (`admissible_image`) before it is staged. The shared
//! socket documents no path for other files, so those are staged under the
//! profile's `cache/uriel-uploads/` and the agent is told where they are; it
//! reads them with its file tools.
//!
//! The image type is sniffed from the bytes, never taken from the client.
//! A staged upload belongs to the user and profile that uploaded it, is
//! single-use, and expires after an hour (its file is deleted if never sent).

use std::collections::HashMap;
use std::io::Write;
use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt};
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

use aionui_api_types::HermesAttachmentDto;
use serde_json::{Value, json};

use crate::domain::HermesError;

pub const MAX_IMAGE_BYTES: usize = 20 * 1024 * 1024;
pub const MAX_FILE_BYTES: usize = 100 * 1024 * 1024;
/// Hermes accepts at most 10 attachments per submission.
pub const MAX_PER_MESSAGE: usize = 10;
const TTL: Duration = Duration::from_secs(3600);

#[derive(Debug, Clone)]
pub struct Staged {
    user: String,
    profile: String,
    pub path: PathBuf,
    pub mime: String,
    pub kind: &'static str,
    pub name: String,
    pub size: u64,
    created: Instant,
}

#[derive(Default)]
pub struct UploadStore {
    staged: std::sync::Mutex<HashMap<String, Staged>>,
}

/// `(mime, extension)` when the bytes are an image the host stages: the four
/// types Hermes admits, plus HEIC and HEIF, which are converted to JPEG first.
pub fn sniff_image(bytes: &[u8]) -> Option<(&'static str, &'static str)> {
    if bytes.starts_with(b"\x89PNG\r\n\x1a\n") {
        Some(("image/png", "png"))
    } else if bytes.starts_with(&[0xFF, 0xD8, 0xFF]) {
        Some(("image/jpeg", "jpg"))
    } else if bytes.starts_with(b"GIF87a") || bytes.starts_with(b"GIF89a") {
        Some(("image/gif", "gif"))
    } else if bytes.len() >= 12 && &bytes[..4] == b"RIFF" && &bytes[8..12] == b"WEBP" {
        Some(("image/webp", "webp"))
    } else {
        aionui_runtime::heif::sniff(bytes).map(|mime| {
            if mime == "image/heic" {
                (mime, "heic")
            } else {
                (mime, "heif")
            }
        })
    }
}

/// The image types Hermes's `prompt.submit` attachments admit.
pub fn hermes_admits(mime: &str) -> bool {
    matches!(mime, "image/png" | "image/jpeg" | "image/gif" | "image/webp")
}

/// The upload as Hermes can take it: a HEIC or HEIF photo becomes JPEG (named
/// `<stem>.jpg`, via the shared `aionui_runtime::heif`), anything else is
/// returned untouched. The phone sends HEIC as
/// HEIC; this is the one place it is converted, because Hermes's prompt
/// attachments only admit png, jpeg, gif and webp.
pub async fn admissible_image(file_name: &str, bytes: Vec<u8>) -> Result<(String, Vec<u8>), HermesError> {
    let Some((mime, _)) = sniff_image(&bytes) else {
        return Ok((file_name.to_string(), bytes));
    };
    if hermes_admits(mime) {
        return Ok((file_name.to_string(), bytes));
    }
    if bytes.len() > MAX_IMAGE_BYTES {
        return Err(HermesError::InvalidInput("images can be at most 20 MB".into()));
    }
    // Full resolution: Hermes stages the image and does its own sizing.
    let jpeg = aionui_runtime::heif::to_jpeg(&bytes, None)
        .await
        .map_err(|error| match error {
            aionui_runtime::heif::HeifError::Timeout => HermesError::Timeout,
            aionui_runtime::heif::HeifError::Failed(_) => {
                HermesError::InvalidInput("could not convert the HEIC photo on the host".into())
            }
        })?;
    let name = sanitize_name(file_name);
    let stem = name.rsplit_once('.').map_or(name.as_str(), |(stem, _)| stem);
    Ok((format!("{}.jpg", if stem.is_empty() { "photo" } else { stem }), jpeg))
}

/// A safe display and file name: the last path component, no control
/// characters, at most 120 characters.
pub fn sanitize_name(raw: &str) -> String {
    let last = raw.rsplit(['/', '\\']).next().unwrap_or("").trim();
    let cleaned: String = last
        .chars()
        .filter(|c| !c.is_control())
        .take(120)
        .collect::<String>()
        .trim_start_matches('.')
        .to_string();
    if cleaned.is_empty() {
        "file".to_string()
    } else {
        cleaned
    }
}

fn private_dir(path: &Path) -> Result<(), HermesError> {
    std::fs::DirBuilder::new()
        .recursive(true)
        .mode(0o700)
        .create(path)
        .map_err(|_| HermesError::InvalidInput("could not stage the file on the host".into()))
}

fn write_private(path: &Path, bytes: &[u8]) -> Result<(), HermesError> {
    let mut file = std::fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(path)
        .map_err(|_| HermesError::InvalidInput("could not stage the file on the host".into()))?;
    file.write_all(bytes)
        .map_err(|_| HermesError::InvalidInput("could not stage the file on the host".into()))
}

fn guess_mime(name: &str) -> String {
    let ext = name.rsplit('.').next().unwrap_or("").to_ascii_lowercase();
    match ext.as_str() {
        "pdf" => "application/pdf",
        "txt" | "md" | "log" => "text/plain",
        "csv" => "text/csv",
        "json" => "application/json",
        "zip" => "application/zip",
        "docx" => "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
        "xlsx" => "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
        "pptx" => "application/vnd.openxmlformats-officedocument.presentationml.presentation",
        "mp4" => "video/mp4",
        "mov" => "video/quicktime",
        "mp3" => "audio/mpeg",
        "m4a" => "audio/mp4",
        "wav" => "audio/wav",
        _ => "application/octet-stream",
    }
    .to_string()
}

impl UploadStore {
    /// Drop expired entries and delete their never-sent files.
    fn purge(&self) {
        let expired: Vec<Staged> = {
            let mut staged = self.staged.lock().unwrap_or_else(|p| p.into_inner());
            let ids: Vec<String> = staged
                .iter()
                .filter(|(_, s)| s.created.elapsed() > TTL)
                .map(|(id, _)| id.clone())
                .collect();
            ids.iter().filter_map(|id| staged.remove(id)).collect()
        };
        for item in expired {
            let _ = std::fs::remove_file(&item.path);
        }
    }

    pub fn stage(
        &self,
        user: &str,
        profile: &str,
        home: &Path,
        file_name: &str,
        bytes: &[u8],
    ) -> Result<HermesAttachmentDto, HermesError> {
        self.purge();
        if bytes.is_empty() {
            return Err(HermesError::InvalidInput("the file is empty".into()));
        }
        let id = uuid::Uuid::now_v7().simple().to_string();
        let name = sanitize_name(file_name);
        let (path, mime, kind) = match sniff_image(bytes) {
            // `admissible_image` converts these first; staging one as is would
            // fail the whole submission at Hermes's admission.
            Some((mime, _)) if !hermes_admits(mime) => {
                return Err(HermesError::InvalidInput(
                    "HEIC photos must be converted before staging".into(),
                ));
            }
            Some((mime, ext)) => {
                if bytes.len() > MAX_IMAGE_BYTES {
                    return Err(HermesError::InvalidInput("images can be at most 20 MB".into()));
                }
                let dir = home.join("cache").join("images");
                private_dir(&dir)?;
                (dir.join(format!("uriel-{id}.{ext}")), mime.to_string(), "image")
            }
            None => {
                if bytes.len() > MAX_FILE_BYTES {
                    return Err(HermesError::InvalidInput("files can be at most 100 MB".into()));
                }
                let dir = home.join("cache").join("uriel-uploads").join(&id);
                private_dir(&dir)?;
                (dir.join(&name), guess_mime(&name), "file")
            }
        };
        write_private(&path, bytes)?;
        let staged = Staged {
            user: user.to_string(),
            profile: profile.to_string(),
            path,
            mime: mime.clone(),
            kind,
            name: name.clone(),
            size: bytes.len() as u64,
            created: Instant::now(),
        };
        self.staged
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .insert(id.clone(), staged);
        Ok(HermesAttachmentDto {
            id,
            name,
            mime,
            size: bytes.len() as u64,
            kind: kind.to_string(),
        })
    }

    /// Claim staged uploads for a send. All or nothing: an unknown, expired,
    /// foreign or duplicate id fails the whole claim and claims none.
    pub fn take(&self, user: &str, profile: &str, ids: &[String]) -> Result<Vec<Staged>, HermesError> {
        if ids.is_empty() {
            return Ok(Vec::new());
        }
        if ids.len() > MAX_PER_MESSAGE {
            return Err(HermesError::InvalidInput(format!(
                "at most {MAX_PER_MESSAGE} attachments per message"
            )));
        }
        self.purge();
        let mut staged = self.staged.lock().unwrap_or_else(|p| p.into_inner());
        let mut seen = std::collections::HashSet::new();
        for id in ids {
            let ok = seen.insert(id) && staged.get(id).is_some_and(|s| s.user == user && s.profile == profile);
            if !ok {
                return Err(HermesError::InvalidInput(
                    "an attachment expired; attach it again".into(),
                ));
            }
        }
        Ok(ids.iter().filter_map(|id| staged.remove(id)).collect())
    }

    /// Put claimed uploads back after a send Hermes refused, so a retry works.
    pub fn restore(&self, ids: &[String], items: Vec<Staged>) {
        let mut staged = self.staged.lock().unwrap_or_else(|p| p.into_inner());
        for (id, item) in ids.iter().zip(items) {
            staged.insert(id.clone(), item);
        }
    }
}

/// The text and `attachments` param for a submission carrying uploads.
pub fn compose(text: &str, items: &[Staged]) -> (String, Option<Value>) {
    let images: Vec<Value> = items
        .iter()
        .filter(|s| s.kind == "image")
        .map(|s| json!({"path": s.path.to_string_lossy(), "mime": s.mime}))
        .collect();
    let files: Vec<&Staged> = items.iter().filter(|s| s.kind != "image").collect();
    let mut out = if text.trim().is_empty() {
        "See the attached file(s).".to_string()
    } else {
        text.to_string()
    };
    for file in &files {
        out.push_str(&format!(
            "\n\n[Attached file: {} ({}, {} bytes). Read it from that path.]",
            file.path.display(),
            file.mime,
            file.size
        ));
    }
    let attachments = (!images.is_empty()).then_some(Value::Array(images));
    (out, attachments)
}

#[cfg(test)]
mod tests {
    use super::*;

    const PNG: &[u8] = b"\x89PNG\r\n\x1a\nrest";

    #[test]
    fn sniffing_ignores_names() {
        assert_eq!(sniff_image(PNG), Some(("image/png", "png")));
        assert_eq!(sniff_image(b"RIFF1234WEBPVP8 "), Some(("image/webp", "webp")));
        assert_eq!(sniff_image(b"<svg xmlns="), None);
        assert_eq!(sniff_image(b"%PDF-1.7"), None);
    }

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
    fn heic_and_heif_are_images_but_not_ones_hermes_admits() {
        // An iPhone photo: major `heic`, compatible `mif1`, `heic`.
        let heic = ftyp(b"heic", &[b"mif1", b"heic"]);
        assert_eq!(sniff_image(&heic), Some(("image/heic", "heic")));
        assert_eq!(sniff_image(&ftyp(b"mif1", &[b"heic"])), Some(("image/heic", "heic")));
        assert_eq!(sniff_image(&ftyp(b"heix", &[])), Some(("image/heic", "heic")));
        assert_eq!(sniff_image(&ftyp(b"mif1", &[b"miaf"])), Some(("image/heif", "heif")));
        // AVIF shares the container and is not HEIC; video `ftyp`s are not images.
        assert_eq!(sniff_image(&ftyp(b"avif", &[b"mif1"])), None);
        assert_eq!(sniff_image(&ftyp(b"mif1", &[b"avif"])), None);
        assert_eq!(sniff_image(&ftyp(b"isom", &[b"mp41"])), None);
        assert_eq!(sniff_image(&ftyp(b"qt  ", &[])), None);
        // Brands past the declared box are not read.
        let mut outside = ftyp(b"isom", &[]);
        outside.extend_from_slice(b"heic");
        assert_eq!(sniff_image(&outside), None);
        assert_eq!(sniff_image(b"\0\0\0\x18ftyp"), None, "truncated");

        assert!(!hermes_admits("image/heic"));
        assert!(!hermes_admits("image/heif"));
        assert!(hermes_admits("image/jpeg"));
    }

    #[test]
    fn an_unconverted_heic_is_never_staged_for_hermes() {
        let dir = tempfile::tempdir().unwrap();
        let store = UploadStore::default();
        let heic = ftyp(b"heic", &[b"mif1"]);
        assert!(matches!(
            store.stage("u", "p", dir.path(), "IMG_0001.HEIC", &heic),
            Err(HermesError::InvalidInput(m)) if m.contains("HEIC")
        ));
        assert!(!dir.path().join("cache/images").exists());
    }

    #[tokio::test]
    async fn other_uploads_pass_through_unconverted() {
        let (name, bytes) = admissible_image("photo.png", PNG.to_vec()).await.unwrap();
        assert_eq!((name.as_str(), bytes.as_slice()), ("photo.png", PNG));
        let (name, bytes) = admissible_image("notes.pdf", b"%PDF-1.7".to_vec()).await.unwrap();
        assert_eq!((name.as_str(), bytes.as_slice()), ("notes.pdf", b"%PDF-1.7".as_slice()));
        // An oversized HEIC fails on the image cap before any conversion runs.
        let mut big = ftyp(b"heic", &[b"mif1"]);
        big.resize(MAX_IMAGE_BYTES + 1, 0);
        assert!(matches!(
            admissible_image("big.heic", big).await,
            Err(HermesError::InvalidInput(m)) if m.contains("20 MB")
        ));
    }

    #[cfg(target_os = "macos")]
    #[tokio::test]
    async fn a_real_heic_photo_is_staged_for_hermes_as_jpeg() {
        let heic = aionui_runtime::heif::sample_heic_for_tests()
            .await
            .expect("sips writes HEIC on macOS");
        assert_eq!(sniff_image(&heic), Some(("image/heic", "heic")));

        let (name, jpeg) = admissible_image("IMG_0001.HEIC", heic).await.unwrap();
        assert_eq!(name, "IMG_0001.jpg");
        assert_eq!(sniff_image(&jpeg), Some(("image/jpeg", "jpg")));

        let home = tempfile::tempdir().unwrap();
        let store = UploadStore::default();
        let staged = store.stage("u1", "demo-agent", home.path(), &name, &jpeg).unwrap();
        assert_eq!((staged.kind.as_str(), staged.mime.as_str()), ("image", "image/jpeg"));
        let items = store
            .take("u1", "demo-agent", std::slice::from_ref(&staged.id))
            .unwrap();
        let (_, attachments) = compose("what is this?", &items);
        let attachments = attachments.unwrap();
        assert_eq!(attachments[0]["mime"], "image/jpeg", "Hermes gets a type it admits");
        assert!(attachments[0]["path"].as_str().unwrap().ends_with(".jpg"));
    }

    #[cfg(target_os = "macos")]
    #[tokio::test]
    async fn bytes_that_only_look_like_heic_fail_with_a_clear_error() {
        let fake = ftyp(b"heic", &[b"mif1"]);
        assert!(matches!(
            admissible_image("IMG_0002.HEIC", fake).await,
            Err(HermesError::InvalidInput(m)) if m.contains("could not convert")
        ));
    }

    #[test]
    fn names_are_sanitized() {
        assert_eq!(sanitize_name("../../etc/passwd"), "passwd");
        assert_eq!(sanitize_name("C:\\x\\report.pdf"), "report.pdf");
        assert_eq!(sanitize_name(".env"), "env");
        assert_eq!(sanitize_name("a\nb.txt"), "ab.txt");
        assert_eq!(sanitize_name("   "), "file");
    }

    #[test]
    fn stage_take_and_isolation() {
        let dir = tempfile::tempdir().unwrap();
        let store = UploadStore::default();
        let image = store.stage("u1", "demo-agent", dir.path(), "photo.HEIC", PNG).unwrap();
        assert_eq!((image.kind.as_str(), image.mime.as_str()), ("image", "image/png"));
        let staged_image = dir.path().join(format!("cache/images/uriel-{}.png", image.id));
        assert!(staged_image.is_file(), "images go directly in cache/images");
        let doc = store
            .stage("u1", "demo-agent", dir.path(), "../notes.pdf", b"%PDF-1.7")
            .unwrap();
        assert_eq!(doc.kind, "file");
        assert!(
            dir.path()
                .join(format!("cache/uriel-uploads/{}/notes.pdf", doc.id))
                .is_file()
        );

        // Another user or profile cannot claim them, and a failed claim claims nothing.
        assert!(store.take("u2", "demo-agent", std::slice::from_ref(&image.id)).is_err());
        assert!(
            store
                .take("u1", "sample-project", std::slice::from_ref(&image.id))
                .is_err()
        );
        assert!(
            store
                .take("u1", "demo-agent", &[image.id.clone(), image.id.clone()])
                .is_err()
        );
        let items = store
            .take("u1", "demo-agent", &[image.id.clone(), doc.id.clone()])
            .unwrap();
        assert_eq!(items.len(), 2);
        assert!(
            store.take("u1", "demo-agent", std::slice::from_ref(&image.id)).is_err(),
            "single use"
        );

        let (text, attachments) = compose("", &items);
        assert!(text.starts_with("See the attached file(s)."));
        assert!(text.contains("notes.pdf (application/pdf, 8 bytes)"));
        let attachments = attachments.unwrap();
        assert_eq!(attachments[0]["mime"], "image/png");
        assert_eq!(attachments.as_array().unwrap().len(), 1);
    }

    #[test]
    fn limits_and_empty() {
        let dir = tempfile::tempdir().unwrap();
        let store = UploadStore::default();
        assert!(store.stage("u", "p", dir.path(), "a.txt", b"").is_err());
        let mut big = PNG.to_vec();
        big.resize(MAX_IMAGE_BYTES + 1, 0);
        assert!(matches!(
            store.stage("u", "p", dir.path(), "a.png", &big),
            Err(HermesError::InvalidInput(m)) if m.contains("20 MB")
        ));
        let too_many: Vec<String> = (0..11).map(|i| i.to_string()).collect();
        assert!(store.take("u", "p", &too_many).is_err());
    }
}
