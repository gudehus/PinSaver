//
//  PhotoAlbum.swift
//  Copies selected images into a "PinSaver" album in Photos.
//
import Foundation
import Photos

/// Adds images to the "PinSaver" album in Photos, for example to show them on an Apple TV.
enum PhotoAlbum {
    static let title = "PinSaver"

    /// Returns a message describing the result.
    static func add(_ urls: [URL]) async -> String {
        guard await PHPhotoLibrary.requestAuthorization(for: .readWrite) == .authorized else {
            return String(localized: "PinSaver may not access Photos. Allow full access in System Settings.")
        }
        do {
            let album = try await album()
            // Recognise images already in the album by their original file name.
            var present: Set<String> = []
            PHAsset.fetchAssets(in: album, options: nil).enumerateObjects { asset, _, _ in
                if let name = PHAssetResource.assetResources(for: asset).first?.originalFilename { present.insert(name) }
            }
            var added = 0, skipped = 0, failed = 0
            for url in urls {
                let name = url.lastPathComponent
                if present.contains(name) { skipped += 1; continue }
                CloudFiles.fetch(url)
                do {
                    try await PHPhotoLibrary.shared().performChanges {
                        let request = PHAssetCreationRequest.forAsset()
                        let options = PHAssetResourceCreationOptions()
                        options.originalFilename = name
                        request.addResource(with: .photo, fileURL: url, options: options)
                        if let asset = request.placeholderForCreatedAsset {
                            PHAssetCollectionChangeRequest(for: album)?.addAssets([asset] as NSArray)
                        }
                    }
                    present.insert(name)
                    added += 1
                } catch {
                    failed += 1
                }
            }
            return String(localized: "\(added) added to the “PinSaver” album, \(skipped) already there, \(failed) errors.")
        } catch {
            return String(localized: "The album could not be created: \(error.localizedDescription)")
        }
    }

    private static func find() -> PHAssetCollection? {
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "localizedTitle = %@", title)
        return PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: options).firstObject
    }

    private static func album() async throws -> PHAssetCollection {
        if let album = find() { return album }
        try await PHPhotoLibrary.shared().performChanges {
            _ = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: title)
        }
        guard let album = find() else { throw CocoaError(.fileWriteUnknown) }
        return album
    }
}
