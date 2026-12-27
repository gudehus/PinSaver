//
//  InfoPanel.swift
//  The inspector on the right: details of one image or common values of several.
//
import SwiftUI
import ImageIO

/// Details read from the image file itself.
struct FileFacts {
    var size: Int?
    var loaded: Date?
    var width: Int?
    var height: Int?
    var camera: String?
    var taken: String?

    init(url: URL) {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .creationDateKey])
        size = values?.fileSize
        loaded = values?.creationDate
        guard CloudFiles.isLocal(url), let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return }
        width = properties[kCGImagePropertyPixelWidth] as? Int
        height = properties[kCGImagePropertyPixelHeight] as? Int
        let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        let parts = [tiff?[kCGImagePropertyTIFFMake] as? String, tiff?[kCGImagePropertyTIFFModel] as? String].compactMap { $0 }
        if !parts.isEmpty { camera = parts.joined(separator: " ") }
        let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any]
        taken = exif?[kCGImagePropertyExifDateTimeOriginal] as? String
    }
}

struct InfoPanel: View {
    let urls: [URL]
    @ObservedObject var library: Library
    @Environment(\.openURL) private var openURL
    /// Common values of several images, computed in the background.
    @State private var shared: [String?]?

    private static let labels: [LocalizedStringKey] = [
        "Title", "Description", "Alt text", "Pin date", "Pinned by", "Creator", "Source", "Saves",
        "Dominant color", "Pin ID", "Folder", "File name", "Date downloaded", "Dimensions", "File size", "Camera", "Taken"
    ]
    private static let color = 8
    /// Rows from this index on come from the file, those before from Pinterest.
    private static let firstFileRow = 10

    var body: some View {
        if urls.count == 1 {
            details(urls[0])
        } else if urls.count > 1 {
            summary
        } else {
            Text("No image selected.")
                .foregroundStyle(.secondary)
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// Values in the order of `labels`.
    nonisolated private static func values(_ url: URL, _ meta: PinMeta?) -> [String?] {
        let file = FileFacts(url: url)
        return [
            meta?.title, meta?.note, meta?.altText,
            meta?.pinDate?.formatted(date: .long, time: .shortened),
            meta?.pinner, meta?.creator, meta?.domain,
            meta?.saves.map { "\($0)×" },
            meta?.color, meta?.pinID,
            folderTitle(url.deletingLastPathComponent().lastPathComponent),
            url.lastPathComponent,
            file.loaded?.formatted(date: .long, time: .shortened),
            file.width.flatMap { w in file.height.map { String(localized: "\(w) × \($0) pixels") } },
            file.size.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) },
            file.camera, file.taken
        ]
    }

    private func details(_ url: URL) -> some View {
        let meta = library.meta(for: url)
        let values = Self.values(url, meta)
        return panel {
            if meta != nil {
                ForEach(0..<Self.firstFileRow, id: \.self) { row($0, values[$0]) }
            } else {
                Text("No Pinterest details yet. Run “Download” once for this account to add them without downloading images again.")
                    .foregroundStyle(.secondary)
            }
            Divider()
            ForEach(Self.firstFileRow..<Self.labels.count, id: \.self) { row($0, values[$0]) }
            Divider()
            if let id = meta?.pinID ?? pinID(of: url), let page = URL(string: "https://www.pinterest.com/pin/\(id)/") {
                Button { openURL(page) } label: { Label("Open Pin", systemImage: "pin") }
            }
            if let link = meta?.link, let target = URL(string: link), ["http", "https"].contains(target.scheme ?? "") {
                Button { openURL(target) } label: { Label("Open Source", systemImage: "link") }
                    .help(link)
            }
            Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: {
                Label("Show in Finder", systemImage: "folder")
            }
        }
    }

    /// Shows values that are equal for all images, "Various" otherwise.
    private var summary: some View {
        panel {
            Text("\(urls.count) images selected").font(.headline)
            if let shared = shared {
                ForEach(0..<Self.firstFileRow, id: \.self) { row($0, shared[$0]) }
                Divider()
                ForEach(Self.firstFileRow..<Self.labels.count, id: \.self) { row($0, shared[$0]) }
            } else {
                ProgressView().controlSize(.small)
            }
            Divider()
            Button { NSWorkspace.shared.activateFileViewerSelecting(urls) } label: {
                Label("Show in Finder", systemImage: "folder")
            }
        }
        .task(id: urls) {
            shared = nil
            let items = urls.map { ($0, library.meta(for: $0)) }
            let various = String(localized: "Various")
            let work = Task.detached { () -> [String?] in
                var result = Self.values(items[0].0, items[0].1)
                var differs = Set<Int>()
                for (url, meta) in items.dropFirst() {
                    if Task.isCancelled { break }
                    let next = Self.values(url, meta)
                    for i in result.indices where !differs.contains(i) && next[i] != result[i] {
                        differs.insert(i)
                        result[i] = various
                    }
                    if differs.count == result.count { break }
                }
                return result
            }
            let result = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            if !Task.isCancelled { shared = result }
        }
    }

    private func panel<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10, content: content)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func row(_ index: Int, _ value: String?) -> some View {
        if let value = value, !value.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                Text(Self.labels[index]).font(.caption).foregroundStyle(.secondary)
                HStack {
                    if index == Self.color, let color = hexColor(value) {
                        RoundedRectangle(cornerRadius: 3).fill(color).frame(width: 28, height: 14)
                    }
                    Text(value).textSelection(.enabled)
                }
            }
        }
    }

    private func hexColor(_ hex: String) -> Color? {
        guard hex.hasPrefix("#"), hex.count == 7, let v = Int(hex.dropFirst(), radix: 16) else { return nil }
        return Color(red: Double(v >> 16 & 255) / 255, green: Double(v >> 8 & 255) / 255, blue: Double(v & 255) / 255)
    }
}

/// Pin number from file names such as pinterest_123_abc.jpg
func pinID(of url: URL) -> String? {
    let parts = url.deletingPathExtension().lastPathComponent.split(separator: "_")
    return parts.count > 1 && parts[0] == "pinterest" ? String(parts[1]) : nil
}
