import Foundation
import UniformTypeIdentifiers
import Darwin

struct GalleryPhoto: Equatable {
    let url: URL
    let date: Date
    let isLocal: Bool
}

struct GalleryMonth {
    let start: Date
    let photos: [GalleryPhoto]
    var title: String { start.formatted(.dateTime.month(.wide).year()) }
}

struct GalleryLibrary {
    private static let key = "Explorer.galleryFolders"
    let months: [GalleryMonth]
    let count: Int
    let unavailable: Int
    let truncated: Bool

    static func folders(_ defaults: UserDefaults = .standard) -> [URL] {
        let paths = defaults.stringArray(forKey: key) ?? [
            Locations.user.appendingPathComponent("Pictures", isDirectory: true).path
        ]
        return paths.map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    /// Removing a source only removes its reference from the collection.
    static func setFolders(_ folders: [URL], defaults: UserDefaults = .standard) {
        var paths = Set<String>()
        defaults.set(folders.filter(\.isFileURL).map(\.path)
            .filter { paths.insert($0).inserted }, forKey: key)
    }

    static func canReadPhoto(_ url: URL) -> Bool {
        guard CloudStatus.canPreview(url) else { return false }
        guard CloudStatus.Provider.at(url) != nil else { return true }
        return CloudStatus.read(url, folder: false)?.canRead == true
    }

    init(_ photos: [GalleryPhoto] = [], unavailable: Int = 0, truncated: Bool = false,
         calendar: Calendar = .current) {
        count = photos.count
        self.unavailable = unavailable
        self.truncated = truncated
        let sections = Dictionary(grouping: photos) { photo in
            calendar.dateInterval(of: .month, for: photo.date)?.start ?? photo.date
        }
        months = sections.keys.sorted(by: >).map { start in
            let sorted = sections[start]!.sorted {
                if $0.date != $1.date { return $0.date > $1.date }
                return $0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending
            }
            return GalleryMonth(start: start, photos: sorted)
        }
    }

    func photo(at index: IndexPath) -> GalleryPhoto? {
        guard index.count == 2, months.indices.contains(index[0]),
              months[index[0]].photos.indices.contains(index[1]) else { return nil }
        return months[index[0]].photos[index[1]]
    }

    /// Never walk into a package such as a Photos library, an unmaterialised
    /// directory, a symlink, or another mounted volume inside the chosen root.
    static func scan(_ roots: [URL], limit: Int = 50_000,
                     canPreview: (URL) -> Bool = GalleryLibrary.canReadPhoto,
                     progress: (Int) -> Void = { _ in }, cancelled: () -> Bool) -> GalleryLibrary {
        var skipped = 0
        var photos = [GalleryPhoto]()
        var visited = Set<String>()
        var lastProgress: TimeInterval = 0
        for root in roots where root.isFileURL {
            if cancelled() { return GalleryLibrary() }
            var top = stat()
            guard lstat(root.path, &top) == 0, top.st_mode & S_IFMT == S_IFDIR,
                  top.st_flags & UInt32(SF_DATALESS) == 0,
                  (try? root.resourceValues(forKeys: [.isPackageKey]).isPackage) != true,
                  let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [],
                      options: [.skipsHiddenFiles, .skipsPackageDescendants],
                      errorHandler: { _, _ in skipped += 1; return true }) else {
                skipped += 1
                continue
            }
            while let url = walker.nextObject() as? URL {
                if cancelled() { return GalleryLibrary() }
                var info = stat()
                guard lstat(url.path, &info) == 0, info.st_dev == top.st_dev else {
                    if url.hasDirectoryPath { walker.skipDescendants() }
                    skipped += 1
                    continue
                }
                if info.st_mode & S_IFMT == S_IFDIR {
                    if info.st_flags & UInt32(SF_DATALESS) != 0 { walker.skipDescendants(); skipped += 1 }
                    continue
                }
                guard info.st_mode & S_IFMT == S_IFREG,
                      UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true,
                      visited.insert(url.path).inserted else { continue }
                if photos.count >= limit { return GalleryLibrary(photos, unavailable: skipped, truncated: true) }
                let local = info.st_flags & UInt32(SF_DATALESS) == 0 && canPreview(url)
                let date = autoreleasepool { () -> Date in
                    // Read indexed capture dates when available, without decoding a library of originals.
                    if local, !url.onExternalVolume,
                       let date = NSMetadataItem(url: url)?.value(forAttribute: "kMDItemContentCreationDate") as? Date {
                        return date
                    }
                    return Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec))
                }
                photos.append(GalleryPhoto(url: url, date: date, isLocal: local))
                let now = ProcessInfo.processInfo.systemUptime
                if now - lastProgress > 0.3 { lastProgress = now; progress(photos.count) }
            }
        }
        return GalleryLibrary(photos, unavailable: skipped)
    }
}
