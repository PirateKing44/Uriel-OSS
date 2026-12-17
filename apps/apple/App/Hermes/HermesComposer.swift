//
//  HermesComposer.swift
//  CommandCenter
//
//  Hermes's parts of the shared composer (`ChatComposer`): the pending
//  upload model, the reply bar and the upload chips (photos and files upload
//  as soon as they are picked).
//

import CommandCenterCore
import SwiftUI
import UIKit

/// A file picked for the next message, uploading or staged on the host.
struct HermesPendingAttachment: Identifiable, Equatable {
    enum State: Equatable {
        case uploading
        case ready(HermesAttachment)
        case failed(String)
    }

    let id = UUID()
    var name: String
    var isImage: Bool
    /// A small decoded thumbnail, never the photo's bytes.
    var preview: UIImage?
    var progress = 0.0
    var state: State = .uploading

    var ready: HermesAttachment? {
        if case let .ready(attachment) = state { return attachment }
        return nil
    }

    var uploading: Bool { state == .uploading }
}

/// A draft photo open full screen.
struct HermesDraftImage: Identifiable {
    let id = UUID()
    let image: UIImage
    let name: String
}

/// What the next message answers, above the field until it is sent or cancelled.
struct HermesReplyBar: View {
    let name: String
    let quote: String
    let onCancel: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrowshape.turn.up.left.fill")
                .font(.footnote)
                .foregroundStyle(Brand.accent)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text("Replying to \(name)").font(.caption.weight(.semibold))
                Text(quote).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 4)
            Button(action: onCancel) {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Cancel reply")
            .accessibilityIdentifier("hermes.reply.cancel")
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.08)) }
        .accessibilityIdentifier("hermes.reply")
    }
}

/// An upload chip: thumbnail or file icon, progress ring, a remove x, and the error.
struct HermesAttachmentChip: View {
    let item: HermesPendingAttachment
    let remove: () -> Void
    /// Tapping the chip itself (not its x) previews the attachment.
    var open: () -> Void = {}

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                thumb
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.name).font(.caption.weight(.medium)).lineLimit(1).truncationMode(.middle)
                    if case let .failed(message) = item.state {
                        Text(message).font(.caption2).foregroundStyle(.red).lineLimit(2)
                    } else if item.uploading {
                        Text(item.progress > 0 ? "Uploading \(Int(item.progress * 100))%" : "Uploading").font(.caption2).foregroundStyle(.secondary)
                    } else {
                        Text(item.isImage ? "Image" : "File").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: 150, alignment: .leading)
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: open)
            .accessibilityAddTraits(.isButton)
            .accessibilityHint("Opens a preview")
            Button(action: remove) {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove \(item.name)")
        }
        .padding(6)
        .padding(.trailing, 2)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.08)) }
    }

    private var thumb: some View {
        ZStack {
            if let image = item.preview {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: item.isImage ? "photo" : "doc").foregroundStyle(.secondary)
            }
            if item.uploading {
                Color.black.opacity(0.35)
                ProgressView(value: max(0.05, item.progress)).progressViewStyle(.circular).tint(.white).controlSize(.small)
            } else if case .failed = item.state {
                Color.red.opacity(0.25)
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
            }
        }
        .frame(width: 38, height: 38)
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
}
