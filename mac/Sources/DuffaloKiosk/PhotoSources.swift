import Foundation
import Photos
import ImageIO
import UniformTypeIdentifiers
import CryptoKit
import AppKit

/// Photos for the backdrop from an Apple Photos album or a folder. Either way the page gets a
/// list of URLs, and each photo is served scaled to the screen as a JPEG (so a 48-megapixel
/// HEIC from a phone costs the page no more than any other backdrop), cached on disk.
enum PhotoSources {
    /// Most photos a list offers at once. A big library still shows variety: a different
    /// selection each day, the same one all day (so the page's list doesn't churn).
    static let listLimit = 1000

    static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "heic", "heif", "webp", "gif", "tif", "tiff", "avif"]

    /// Shuffles the same way all day and differently each day.
    static func dailySelection<T>(_ items: [T]) -> [T] {
        guard items.count > listLimit else { return items }
        let day = Calendar.current.ordinality(of: .day, in: .era, for: Date()) ?? 0
        var rng = SeededRandom(seed: UInt64(day))
        return Array(items.shuffled(using: &rng).prefix(listLimit))
    }

    struct SeededRandom: RandomNumberGenerator {
        var state: UInt64
        init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }
        mutating func next() -> UInt64 { // splitmix64
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    // MARK: - Scaled copies

    static let scaledDir = Paths.cache.appendingPathComponent("photos", isDirectory: true)

    private static func cacheURL(for key: String) -> URL {
        let digest = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return scaledDir.appendingPathComponent("\(digest.prefix(32)).jpg")
    }

    static func cached(_ key: String, make: () async -> Data?) async -> Data? {
        let url = cacheURL(for: key)
        if let data = try? Data(contentsOf: url) {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
            return data
        }
        guard let data = await make() else { return nil }
        try? FileManager.default.createDirectory(at: scaledDir, withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
        return data
    }

    /// Drops scaled copies nobody has shown for a month.
    static func pruneCache() {
        let fm = FileManager.default
        let cutoff = Date().addingTimeInterval(-30 * 24 * 3600)
        for url in (try? fm.contentsOfDirectory(at: scaledDir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if modified < cutoff { try? fm.removeItem(at: url) }
        }
    }

    /// A JPEG no larger than `maxPixel` on its long side, upright (EXIF orientation applied).
    static func scaledJPEG(source: CGImageSource, maxPixel: Int) -> Data? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return jpeg(image)
    }

    static func jpeg(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }
}

// MARK: - Folder

enum FolderSource {
    /// Image files under the folder, as paths relative to it. Hidden files and packages (a
    /// Photos library, say) are skipped.
    static func list(folder: String, subfolders: Bool) -> [String] {
        let root = URL(fileURLWithPath: folder, isDirectory: true).standardizedFileURL
        let fm = FileManager.default
        var found: [String] = []
        let isImage = { (url: URL) in PhotoSources.imageExtensions.contains(url.pathExtension.lowercased()) }
        if subfolders {
            let walker = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey],
                                       options: [.skipsHiddenFiles, .skipsPackageDescendants])
            while let url = walker?.nextObject() as? URL {
                if isImage(url), (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
                    found.append(String(url.standardizedFileURL.path.dropFirst(root.path.count + 1)))
                }
                if found.count >= 50_000 { break }
            }
        } else {
            let items = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
            found = items.filter(isImage).map(\.lastPathComponent)
        }
        return PhotoSources.dailySelection(found.sorted())
    }

    /// The file `relative` under `folder`, refusing anything that would leave the folder.
    static func resolve(folder: String, relative: String) -> URL? {
        let root = URL(fileURLWithPath: folder, isDirectory: true).standardizedFileURL
        guard !relative.isEmpty, !relative.split(separator: "/").contains(where: { $0 == ".." || $0.hasPrefix(".") }) else { return nil }
        let url = root.appendingPathComponent(relative).standardizedFileURL
        guard url.path.hasPrefix(root.path + "/") else { return nil }
        return url
    }

    static func jpeg(folder: String, relative: String, maxPixel: Int) async -> Data? {
        guard let url = resolve(folder: folder, relative: relative),
              let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate else { return nil }
        return await PhotoSources.cached("file|\(url.path)|\(modified.timeIntervalSince1970)|\(maxPixel)") {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            return PhotoSources.scaledJPEG(source: source, maxPixel: maxPixel)
        }
    }
}

// MARK: - Apple Photos

enum PhotoLibrary {
    struct Album: Identifiable, Hashable, Sendable {
        let id: String
        let title: String
        let count: Int
    }

    static var status: PHAuthorizationStatus { PHPhotoLibrary.authorizationStatus(for: .readWrite) }
    static var canRead: Bool { status == .authorized || status == .limited }

    static func requestAccess() async -> PHAuthorizationStatus {
        await PHPhotoLibrary.requestAuthorization(for: .readWrite)
    }

    private static func imageCount(_ collection: PHAssetCollection) -> Int {
        PHAsset.fetchAssets(in: collection, options: imageOptions()).count
    }

    private static func imageOptions() -> PHFetchOptions {
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        return options
    }

    /// Favorites first, then your albums by name, then shared albums.
    static func albums() -> [Album] {
        guard canRead else { return [] }
        var out: [Album] = []
        PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: .smartAlbumFavorites, options: nil)
            .enumerateObjects { c, _, _ in out.append(Album(id: c.localIdentifier, title: c.localizedTitle ?? "Favorites", count: imageCount(c))) }
        var mine: [Album] = [], shared: [Album] = []
        PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: nil)
            .enumerateObjects { c, _, _ in mine.append(Album(id: c.localIdentifier, title: c.localizedTitle ?? "Untitled", count: imageCount(c))) }
        PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumCloudShared, options: nil)
            .enumerateObjects { c, _, _ in shared.append(Album(id: c.localIdentifier, title: c.localizedTitle ?? "Shared", count: imageCount(c))) }
        let byTitle = { (a: Album, b: Album) in a.title.localizedStandardCompare(b.title) == .orderedAscending }
        return out + mine.sorted(by: byTitle) + shared.sorted(by: byTitle)
    }

    /// The album's photos (not videos), as Photos identifiers.
    static func assetIDs(album: String) -> [String] {
        guard canRead,
              let collection = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [album], options: nil).firstObject else { return [] }
        var ids: [String] = []
        PHAsset.fetchAssets(in: collection, options: imageOptions()).enumerateObjects { asset, _, _ in ids.append(asset.localIdentifier) }
        return PhotoSources.dailySelection(ids)
    }

    static func jpeg(id: String, maxPixel: Int) async -> Data? {
        guard canRead, let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else { return nil }
        let version = asset.modificationDate?.timeIntervalSince1970 ?? 0
        return await PhotoSources.cached("photos|\(id)|\(version)|\(maxPixel)") {
            await render(asset, maxPixel: maxPixel)
        }
    }

    /// Asks Photos for the picture at screen size. With iCloud Photos' "Optimize Mac Storage"
    /// the full-size original may only be in iCloud, so Photos is allowed to download it.
    private static func render(_ asset: PHAsset, maxPixel: Int) async -> Data? {
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .exact
        options.isNetworkAccessAllowed = true
        options.version = .current
        let size = CGSize(width: maxPixel, height: maxPixel)
        let box = ResumeOnce<Data?>()
        return await withCheckedContinuation { continuation in
            box.continuation = continuation
            PHImageManager.default().requestImage(for: asset, targetSize: size, contentMode: .aspectFit, options: options) { image, info in
                if (info?[PHImageResultIsDegradedKey] as? Bool) == true { return } // a quick preview; the real one follows
                var rect = CGRect.zero
                let data = image?.cgImage(forProposedRect: &rect, context: nil, hints: nil).flatMap(PhotoSources.jpeg)
                if data == nil { log("Photos could not provide \(asset.localIdentifier): \(String(describing: info?[PHImageErrorKey]))") }
                box.resume(data)
            }
        }
    }
}

/// PhotoKit may call back more than once; a continuation must be resumed exactly once.
final class ResumeOnce<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    var continuation: CheckedContinuation<T, Never>?

    func resume(_ value: T) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(returning: value)
    }
}
