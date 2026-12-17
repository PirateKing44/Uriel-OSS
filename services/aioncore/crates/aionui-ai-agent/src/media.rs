//! Capability-aware partition of message attachments into native media
//! blocks vs path-text files.
//!
//! Applied at agent dispatch time — the only layer that knows the target
//! agent's prompt capabilities. The persisted/broadcast message keeps the
//! full `[[AION_FILES]]` form (UI chips and history are untouched); only
//! the agent-bound copy is rewritten. Mirrors the aionrs precedent in
//! `manager/aionrs/content.rs`: strip the trailing marker block when it
//! matches `files` exactly, then rebuild.

use std::path::Path;

use aionui_common::constants::AIONUI_FILES_MARKER;
use tracing::warn;

use crate::types::PromptMediaCaps;

/// Max bytes for a single attachment sent as an inline base64 content block.
/// Above this the attachment degrades to a path (Claude's hard per-image API
/// limit, and a sane ceiling for one wire frame).
pub const MAX_MEDIA_BLOCK_BYTES: u64 = 5 * 1024 * 1024;

/// Coarse media classification for prompt content blocks.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum MediaKind {
    Image,
    Audio,
}

/// An attachment that should be delivered as a native content block.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MediaAttachment {
    /// Absolute path on the local filesystem.
    pub path: String,
    /// Full mime type (e.g. `image/png`, `audio/mpeg`).
    pub mime: String,
    pub kind: MediaKind,
}

/// Result of [`partition_media`].
#[derive(Debug)]
pub struct MediaPartition {
    /// Agent-bound content: the user text with the `[[AION_FILES]]` block
    /// re-appended containing only the non-media paths. Byte-identical to the
    /// input when nothing partitions to media.
    pub content: String,
    /// Attachments that stay as path text / resource links, in order.
    pub path_files: Vec<String>,
    /// Attachments to send as native blocks, in order.
    pub media: Vec<MediaAttachment>,
}

/// Split `files` into native-block media vs path attachments, honoring the
/// agent's declared capabilities, and rewrite `content`'s trailing marker
/// block to list only the path attachments.
///
/// Degradation rules (attachment stays a path): capability not declared,
/// non-media mime, SVG (vision APIs reject it), file missing/unreadable, or
/// larger than [`MAX_MEDIA_BLOCK_BYTES`]. With `caps == default()` the input
/// passes through byte-identical.
pub fn partition_media(content: &str, files: &[String], caps: PromptMediaCaps) -> MediaPartition {
    if files.is_empty() || caps == PromptMediaCaps::default() {
        return MediaPartition {
            content: content.to_owned(),
            path_files: files.to_vec(),
            media: Vec::new(),
        };
    }

    let mut path_files = Vec::new();
    let mut media = Vec::new();
    for path in files {
        match classify(path, caps) {
            Some(attachment) => media.push(attachment),
            None => path_files.push(path.clone()),
        }
    }

    let content = if media.is_empty() {
        content.to_owned()
    } else {
        append_files_marker(strip_files_marker(content, files), &path_files)
    };
    MediaPartition {
        content,
        path_files,
        media,
    }
}

/// Classify one attachment; `Some` means "send as a native block".
fn classify(path: &str, caps: PromptMediaCaps) -> Option<MediaAttachment> {
    let mime = mime_guess::from_path(path).first()?;
    let kind = match mime.type_().as_str() {
        // SVG is source text, not a raster image — vision APIs reject it.
        "image" if caps.image && mime.subtype() != "svg" => MediaKind::Image,
        "audio" if caps.audio => MediaKind::Audio,
        _ => return None,
    };
    match std::fs::metadata(path) {
        Ok(meta) if meta.is_file() && meta.len() <= MAX_MEDIA_BLOCK_BYTES => Some(MediaAttachment {
            path: path.to_owned(),
            mime: mime.essence_str().to_owned(),
            kind,
        }),
        Ok(meta) if meta.is_file() => {
            warn!(
                path,
                bytes = meta.len(),
                "media attachment exceeds block size limit; sending as path"
            );
            None
        }
        _ => {
            warn!(path, "media attachment unreadable; sending as path");
            None
        }
    }
}

/// Strip the trailing `[[AION_FILES]]` block iff its path list matches
/// `files` exactly (same validation as aionrs `strip_attachment_metadata`);
/// otherwise return `content` unchanged.
fn strip_files_marker<'a>(content: &'a str, files: &[String]) -> &'a str {
    let Some((user_text, metadata)) = content.rsplit_once(AIONUI_FILES_MARKER) else {
        return content;
    };
    let metadata_files = metadata.lines().map(str::trim).filter(|line| !line.is_empty());
    if metadata_files.eq(files.iter().map(String::as_str)) {
        user_text.strip_suffix("\n\n").unwrap_or(user_text)
    } else {
        content
    }
}

/// Re-append the marker block in the exact `resolve_chat_message` format.
fn append_files_marker(content: &str, paths: &[String]) -> String {
    if paths.is_empty() {
        content.to_owned()
    } else {
        format!("{content}\n\n{AIONUI_FILES_MARKER}\n{}", paths.join("\n"))
    }
}

/// The agent-bound text with the `[[AION_FILES]]` block listing EVERY
/// attachment — media included — regardless of what [`partition_media`] moved
/// to a native block.
///
/// For callers whose only path-delivery channel is the text itself (the ACP
/// `session/prompt` path emits no resource links: a non-media attachment rides
/// solely as a marker line). A native media block carries bytes, not a path, so
/// dropping the media path from the marker leaves such an agent able to see the
/// image but unable to open the file.
///
/// Not the same as returning `content` untouched: when `content` carries no
/// marker at all, this appends one for the full list, so a caller can never
/// lose the non-media paths [`partition_media`] would have re-appended. When
/// `content` does carry the exact marker for `files`, the result is
/// byte-identical to `content`.
pub fn content_with_all_paths(content: &str, files: &[String]) -> String {
    append_files_marker(strip_files_marker(content, files), files)
}

/// Read a media attachment's bytes, degrading to `None` (caller falls back to
/// the path form) when the file vanished or grew past the limit between
/// classification and read.
pub async fn read_media_bytes(attachment: &MediaAttachment) -> Option<Vec<u8>> {
    match tokio::fs::read(Path::new(&attachment.path)).await {
        Ok(bytes) if bytes.len() as u64 <= MAX_MEDIA_BLOCK_BYTES => Some(bytes),
        Ok(bytes) => {
            warn!(path = %attachment.path, bytes = bytes.len(), "media attachment exceeds block size limit at read; sending as path");
            None
        }
        Err(err) => {
            warn!(path = %attachment.path, error = %err, "media attachment read failed; sending as path");
            None
        }
    }
}

/// Long edge, in pixels, of a HEIC photo converted for a prompt block. Vision
/// providers downscale larger images anyway, and it keeps a 12 MP photo's
/// JPEG well under [`MAX_MEDIA_BLOCK_BYTES`].
pub const HEIF_PROMPT_MAX_PIXELS: u32 = 2048;

/// The bytes and mime type a native media block carries.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MediaPayload {
    pub bytes: Vec<u8>,
    pub mime: String,
}

/// Read a media attachment for a native block, ready for any provider.
///
/// A HEIC/HEIF photo (by its mime type, or by its bytes when the name lies) is
/// converted to JPEG here, at send time: model providers take png, jpeg, gif
/// and webp, and a `image/heic` block can fail the turn. The uploaded file
/// stays HEIC on disk; only these bytes are JPEG. `None` (the caller then sends
/// the path instead of an image block) when the read fails or the conversion
/// fails or comes out over the block size limit.
pub async fn load_media(attachment: &MediaAttachment) -> Option<MediaPayload> {
    let bytes = read_media_bytes(attachment).await?;
    let heif = attachment.kind == MediaKind::Image
        && (aionui_runtime::heif::is_heif_mime(&attachment.mime) || aionui_runtime::heif::sniff(&bytes).is_some());
    if !heif {
        return Some(MediaPayload {
            bytes,
            mime: attachment.mime.clone(),
        });
    }
    match aionui_runtime::heif::to_jpeg(&bytes, Some(HEIF_PROMPT_MAX_PIXELS)).await {
        Ok(jpeg) if jpeg.len() as u64 <= MAX_MEDIA_BLOCK_BYTES => Some(MediaPayload {
            bytes: jpeg,
            mime: "image/jpeg".to_owned(),
        }),
        Ok(jpeg) => {
            warn!(path = %attachment.path, bytes = jpeg.len(), "converted HEIC exceeds block size limit; sending as path");
            None
        }
        Err(err) => {
            warn!(path = %attachment.path, error = %err, "HEIC attachment could not be converted; sending as path");
            None
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const CAPS_IMAGE: PromptMediaCaps = PromptMediaCaps {
        image: true,
        audio: false,
    };
    const CAPS_ALL: PromptMediaCaps = PromptMediaCaps {
        image: true,
        audio: true,
    };

    fn inline(content: &str, paths: &[&str]) -> String {
        format!("{content}\n\n{AIONUI_FILES_MARKER}\n{}", paths.join("\n"))
    }

    fn temp_file(name: &str, bytes: &[u8]) -> String {
        let dir = std::env::temp_dir().join("aionui-media-tests");
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join(name);
        std::fs::write(&path, bytes).unwrap();
        path.to_string_lossy().into_owned()
    }

    #[test]
    fn no_caps_is_byte_identical_passthrough() {
        let img = temp_file("a.png", b"png");
        let content = inline("hello", &[&img]);
        let part = partition_media(&content, std::slice::from_ref(&img), PromptMediaCaps::default());
        assert_eq!(part.content, content);
        assert_eq!(part.path_files, vec![img]);
        assert!(part.media.is_empty());
    }

    #[test]
    fn image_partitions_to_media_and_marker_is_removed() {
        let img = temp_file("b.png", b"png");
        let content = inline("look at this", &[&img]);
        let part = partition_media(&content, std::slice::from_ref(&img), CAPS_IMAGE);
        assert_eq!(part.content, "look at this");
        assert!(part.path_files.is_empty());
        assert_eq!(part.media.len(), 1);
        assert_eq!(part.media[0].mime, "image/png");
        assert_eq!(part.media[0].kind, MediaKind::Image);
    }

    #[test]
    fn mixed_files_keep_non_media_in_marker() {
        let img = temp_file("c.jpg", b"jpg");
        let doc = temp_file("c.pdf", b"pdf");
        let content = inline("mix", &[&img, &doc]);
        let part = partition_media(&content, &[img.clone(), doc.clone()], CAPS_IMAGE);
        assert_eq!(part.content, inline("mix", &[&doc]));
        assert_eq!(part.path_files, vec![doc]);
        assert_eq!(part.media.len(), 1);
        assert_eq!(part.media[0].path, img);
    }

    #[test]
    fn audio_needs_audio_cap() {
        let mp3 = temp_file("d.mp3", b"mp3");
        let content = inline("song", &[&mp3]);
        let no_audio = partition_media(&content, std::slice::from_ref(&mp3), CAPS_IMAGE);
        assert!(no_audio.media.is_empty());
        assert_eq!(no_audio.content, content);
        let with_audio = partition_media(&content, std::slice::from_ref(&mp3), CAPS_ALL);
        assert_eq!(with_audio.media.len(), 1);
        assert_eq!(with_audio.media[0].kind, MediaKind::Audio);
        assert_eq!(with_audio.media[0].mime, "audio/mpeg");
    }

    #[test]
    fn svg_and_missing_and_oversized_stay_paths() {
        let svg = temp_file("e.svg", b"<svg/>");
        let missing = "/nonexistent/aionui-media-test.png".to_owned();
        let big = temp_file("f.png", &vec![0u8; (MAX_MEDIA_BLOCK_BYTES + 1) as usize]);
        let files = vec![svg, missing, big];
        let content = inline("all degrade", &[&files[0], &files[1], &files[2]]);
        let part = partition_media(&content, &files, CAPS_ALL);
        assert!(part.media.is_empty());
        assert_eq!(part.path_files, files);
        assert_eq!(part.content, content);
    }

    #[test]
    fn all_paths_content_keeps_media_paths_in_the_marker() {
        let img = temp_file("h.png", b"png");
        let doc = temp_file("h.pdf", b"pdf");
        let files = vec![img.clone(), doc.clone()];
        let content = inline("mix", &[&img, &doc]);
        // partition drops the image path from the marker...
        let part = partition_media(&content, &files, CAPS_IMAGE);
        assert_eq!(part.content, inline("mix", &[&doc]));
        // ...while the all-paths form keeps both, byte-identical to the input.
        assert_eq!(content_with_all_paths(&content, &files), content);
    }

    #[test]
    fn all_paths_content_appends_a_marker_when_none_present() {
        // The trap this helper exists for: with no marker in `content`, falling
        // back to the raw text would lose EVERY path, and partition would have
        // appended a marker for the non-media ones. Rebuild the full list.
        let img = temp_file("i.png", b"png");
        let doc = temp_file("i.pdf", b"pdf");
        let files = vec![img.clone(), doc.clone()];
        assert_eq!(content_with_all_paths("bare", &files), inline("bare", &[&img, &doc]));
    }

    #[test]
    fn all_paths_content_is_a_noop_without_files() {
        assert_eq!(content_with_all_paths("just text", &[]), "just text");
    }

    #[test]
    fn content_without_marker_still_partitions() {
        let img = temp_file("g.webp", b"webp");
        let part = partition_media("bare", std::slice::from_ref(&img), CAPS_IMAGE);
        assert_eq!(part.content, "bare");
        assert_eq!(part.media.len(), 1);
        assert_eq!(part.media[0].mime, "image/webp");
    }

    /// An `ftyp` box that sniffs as HEIC but is not a decodable image.
    fn fake_heic() -> Vec<u8> {
        let mut out = 24u32.to_be_bytes().to_vec();
        out.extend_from_slice(b"ftypheic\0\0\0\0mif1heic");
        out
    }

    #[tokio::test]
    async fn other_media_is_loaded_as_is() {
        let img = temp_file("plain.png", b"\x89PNG\r\n\x1a\nrest");
        let attachment = MediaAttachment {
            path: img.clone(),
            mime: "image/png".into(),
            kind: MediaKind::Image,
        };
        let payload = load_media(&attachment).await.unwrap();
        assert_eq!(payload.mime, "image/png");
        assert_eq!(payload.bytes, b"\x89PNG\r\n\x1a\nrest");
    }

    #[test]
    fn heic_is_classified_as_an_image_by_its_extension() {
        let img = temp_file("IMG_0001.HEIC", &fake_heic());
        let part = partition_media(&inline("look", &[&img]), std::slice::from_ref(&img), CAPS_IMAGE);
        assert_eq!(part.media.len(), 1);
        assert_eq!(part.media[0].mime, "image/heic", "classify keeps the file's own type");
    }

    #[cfg(target_os = "macos")]
    #[tokio::test]
    async fn a_heic_photo_goes_out_as_jpeg_and_stays_heic_on_disk() {
        let heic = aionui_runtime::heif::sample_heic_for_tests()
            .await
            .expect("sips writes HEIC on macOS");
        let img = temp_file("IMG_0002.HEIC", &heic);
        let part = partition_media(
            &inline("what is this?", &[&img]),
            std::slice::from_ref(&img),
            CAPS_IMAGE,
        );
        let payload = load_media(&part.media[0]).await.unwrap();
        assert_eq!(payload.mime, "image/jpeg");
        assert!(payload.bytes.starts_with(&[0xFF, 0xD8, 0xFF]));
        assert_eq!(std::fs::read(&img).unwrap(), heic, "the upload itself is untouched");
    }

    #[cfg(target_os = "macos")]
    #[tokio::test]
    async fn a_heic_with_a_jpeg_name_is_still_converted() {
        let heic = aionui_runtime::heif::sample_heic_for_tests()
            .await
            .expect("sips writes HEIC on macOS");
        let img = temp_file("mislabelled.jpg", &heic);
        let part = partition_media(&inline("x", &[&img]), std::slice::from_ref(&img), CAPS_IMAGE);
        assert_eq!(part.media[0].mime, "image/jpeg");
        let payload = load_media(&part.media[0]).await.unwrap();
        assert!(
            payload.bytes.starts_with(&[0xFF, 0xD8, 0xFF]),
            "the bytes, not the name, decide"
        );
    }

    #[tokio::test]
    async fn a_heic_that_cannot_be_converted_is_not_sent_as_an_image() {
        let img = temp_file("broken.heic", &fake_heic());
        let attachment = MediaAttachment {
            path: img,
            mime: "image/heic".into(),
            kind: MediaKind::Image,
        };
        assert_eq!(load_media(&attachment).await, None, "the caller falls back to the path");
    }
}
