import Testing
@testable import CommandCenterCore

@Suite("Attachment kind")
struct AttachmentKindTests {
    @Test func imagesByExtension() {
        for name in ["a.png", "b.JPG", "c.jpeg", "d.heic", "e.webp", "f.gif"] {
            #expect(AttachmentKind(name: name) == .image, "\(name) should be an image")
        }
    }

    @Test func videoAndAudioPlayInline() {
        for name in ["clip.mov", "clip.MP4", "clip.m4v", "clip.webm"] {
            let kind = AttachmentKind(name: name)
            #expect(kind == .video)
            #expect(kind.isPlayable)
        }
        for name in ["note.mp3", "note.m4a", "note.wav", "note.flac"] {
            let kind = AttachmentKind(name: name)
            #expect(kind == .audio)
            #expect(kind.isPlayable)
        }
    }

    @Test func pdfAndOtherFilesAreCards() {
        #expect(AttachmentKind(name: "report.pdf") == .pdf)
        #expect(AttachmentKind(name: "notes.txt") == .file)
        #expect(AttachmentKind(name: "archive.zip") == .file)
        #expect(AttachmentKind(name: "no-extension") == .file)
        #expect(!AttachmentKind(name: "notes.txt").isPlayable)
        #expect(!AttachmentKind(name: "notes.txt").isImage)
    }

    @Test func aPathUsesItsFinalComponent() {
        #expect(AttachmentKind(name: "/Volumes/Workspace/demo/01-ad.png") == .image)
        #expect(AttachmentKind(name: "/tmp/take.mov") == .video)
    }

    @Test func kindMatchesTheReplyQuoteWord() {
        #expect(MediaReply.kind(of: "01-ad.png") == "Image")
        #expect(MediaReply.kind(of: "take.mov") == "Video")
        #expect(MediaReply.kind(of: "note.mp3") == "Audio")
        #expect(MediaReply.kind(of: "report.pdf") == "PDF")
        #expect(MediaReply.kind(of: "notes.txt") == "File")
    }
}
