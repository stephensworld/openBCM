// Copyright 2026 Stephan Eichmeier (DL4STE)
// SPDX-License-Identifier: Apache-2.0

import OpenBCMKit
import SwiftUI
import UIKit

/// The binary part of a message: images inline, other files as a row to
/// load and share. Loaded files stay on the device for offline reading.
struct AttachmentView: View {
    @Environment(AppModel.self) private var model
    let file: Attachment
    let message: Message

    @State private var url: URL?
    @State private var image: UIImage?
    @State private var loading = false
    @State private var error: String?
    @State private var showFull = false
    @State private var savedNote: String?

    var body: some View {
        Group {
            if file.isImage, let image {
                imageCard(image)
            } else {
                fileRow
            }
        }
        .task(id: file) { await prepare() }
        .fullScreenCover(isPresented: $showFull) {
            if let image { FullImageView(image: image, title: file.name) }
        }
    }

    // MARK: Image

    private func imageCard(_ image: UIImage) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(.quaternary))
                .onTapGesture { showFull = true }
                .contextMenu { actions }
                .accessibilityLabel(Text("Bild \(file.name)"))
            HStack(spacing: 10) {
                Label(file.name, systemImage: "photo")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                if let savedNote {
                    Text(savedNote).font(.footnote).foregroundStyle(.secondary)
                }
                Menu {
                    actions
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.title3)
                }
                .accessibilityLabel("Bild sichern oder teilen")
            }
        }
    }

    @ViewBuilder private var actions: some View {
        if let image {
            Button {
                PhotoSaver.save(image) { ok in
                    savedNote = ok ? "In Fotos gesichert" : "Sichern nicht erlaubt"
                }
            } label: {
                Label("In Fotos sichern", systemImage: "square.and.arrow.down")
            }
        }
        if let url {
            ShareLink(item: url) {
                Label("Teilen", systemImage: "square.and.arrow.up")
            }
        }
    }

    // MARK: Other files

    private var fileRow: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(.tint)
                .frame(width: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(file.name).font(.subheadline.weight(.medium)).lineLimit(1)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(error == nil ? Color.secondary : Color.red)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            if loading {
                ProgressView()
            } else if let url {
                ShareLink(item: url) {
                    Image(systemName: "square.and.arrow.up").font(.title3)
                }
                .accessibilityLabel("Datei teilen")
            } else {
                Button {
                    Task { await load() }
                } label: {
                    Image(systemName: "arrow.down.circle").font(.title2)
                }
                .accessibilityLabel("Datei laden")
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var icon: String {
        if file.isImage { return "photo" }
        switch file.kind {
        case .sevenPlus: return "doc.text"
        default: return "doc"
        }
    }

    private var detail: String {
        if let error { return error }
        var parts: [String] = []
        if file.kind == .sevenPlus { parts.append("7plus-Datei") }
        if let kb = file.sizeKB { parts.append("\(kb) kB") }
        if url != nil {
            parts.append("auf dem Gerät")
        } else if loading {
            parts.append("wird geladen …")
        }
        return parts.joined(separator: " · ")
    }

    // MARK: Loading

    private func prepare() async {
        if let stored = model.storedAttachment(file, of: message) {
            show(stored)
        } else if file.isImage, model.isOnline, model.loadsByItself(file) {
            await load()
        }
    }

    private func load() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        do {
            show(try await model.attachment(file, of: message))
            error = nil
        } catch {
            self.error = AppModel.describe(error)
        }
    }

    private func show(_ stored: URL) {
        url = stored
        if file.isImage, let data = try? Data(contentsOf: stored) {
            image = UIImage(data: data)
        }
    }
}

/// An image filling the screen, to zoom with two fingers.
private struct FullImageView: View {
    let image: UIImage
    let title: String
    @Environment(\.dismiss) private var dismiss
    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1

    var body: some View {
        NavigationStack {
            GeometryReader { geo in
                ScrollView([.horizontal, .vertical], showsIndicators: false) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(width: geo.size.width * scale, height: geo.size.height * scale)
                }
                .gesture(
                    MagnifyGesture()
                        .onChanged { scale = min(max(lastScale * $0.magnification, 1), 6) }
                        .onEnded { _ in lastScale = scale }
                )
                .onTapGesture(count: 2) {
                    withAnimation { scale = scale > 1 ? 1 : 2.5 }
                    lastScale = scale
                }
            }
            .background(Color.black)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Fertig") { dismiss() }
                }
            }
        }
    }
}

/// Saves an image to the photo library; asks for permission the first time.
private final class PhotoSaver: NSObject, @unchecked Sendable {
    @MainActor private static var pending: [PhotoSaver] = []
    private let done: @MainActor (Bool) -> Void

    private init(done: @escaping @MainActor (Bool) -> Void) { self.done = done }

    @MainActor static func save(_ image: UIImage, done: @escaping @MainActor (Bool) -> Void) {
        let saver = PhotoSaver(done: done)
        pending.append(saver)
        UIImageWriteToSavedPhotosAlbum(image, saver, #selector(finished(_:error:context:)), nil)
    }

    @objc private func finished(_ image: UIImage, error: Error?, context: UnsafeRawPointer?) {
        let ok = error == nil
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                self.done(ok)
                PhotoSaver.pending.removeAll { $0 === self }
            }
        }
    }
}
