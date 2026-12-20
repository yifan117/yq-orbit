// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import Foundation
import Darwin

enum DiskImageInstallerSupport {
    typealias Domain = FileManager.SearchPathDomainMask

    // hdiutil may list both physical disks and images. Refuse ambiguous matches.
    static func imageURL(mountedAt mountURL: URL, hdiutilInfo: Data) -> URL? {
        guard mountURL.isFileURL,
              let dict = try? PropertyListSerialization.propertyList(from: hdiutilInfo, format: nil) as? [String: Any],
              let volumes = dict["images"] as? [[String: Any]] else { return nil }
        let expected = canonical(mountURL)
        var matches = Set<URL>()
        for volume in volumes {
            guard let devices = volume["system-entities"] as? [[String: Any]] else { continue }
            let mounted = devices.compactMap { $0["mount-point"] as? String }
            guard mounted.contains(where: { $0.hasPrefix("/") && canonical(URL(fileURLWithPath: $0)) == expected })
            else { continue }
            guard let path = volume["image-path"] as? String, path.hasPrefix("/"),
                  !path.utf8.contains(0), (path as NSString).pathExtension.lowercased() == "dmg" else { return nil }
            matches.insert(URL(fileURLWithPath: path, isDirectory: false))
        }
        return matches.count == 1 ? matches.first : nil
    }

    // Resolve the existing ancestor even when a staging folder has not been created.
    private static func canonical(_ url: URL) -> String {
        let fs = FileManager.default
        var cursor = url.standardizedFileURL
        var tail = [String]()
        while cursor.path != "/" && !fs.fileExists(atPath: cursor.path) {
            tail.append(cursor.lastPathComponent)
            let parent = cursor.deletingLastPathComponent()
            guard parent.path != cursor.path else { break }
            cursor = parent
        }
        return tail.reversed().reduce(cursor.resolvingSymlinksInPath()) {
            $0.appendingPathComponent($1, isDirectory: false)
        }.path
    }

    static func offersInstall(volumeIsBrowsable: Bool?, imageURL: URL, temporaryDirectories: [URL]) -> Bool {
        guard volumeIsBrowsable == true, imageURL.isFileURL else { return false }
        let excluded = Set(temporaryDirectories.map(canonical))
        var folder = URL(fileURLWithPath: canonical(imageURL)).deletingLastPathComponent()
        while true {
            if excluded.contains(folder.path) { return false }
            let marker = folder.appendingPathComponent(".yqutilities-no-install")
            if FileManager.default.fileExists(atPath: marker.path) { return false }
            if folder.path == "/" { return true }
            folder.deleteLastPathComponent()
        }
    }

    static func hasDownloadOrigin(_ imageURL: URL, downloadsURL: URL?) -> Bool {
        guard imageURL.isFileURL else { return false }
        if let downloadsURL, canonical(imageURL).hasPrefix(canonical(downloadsURL) + "/") { return true }
        return imageURL.withUnsafeFileSystemRepresentation { path in
            guard let path else { return false }
            return getxattr(path, "com.apple.quarantine", nil, 0, 0, XATTR_NOFOLLOW) > 0
        }
    }

    static func applicationsDomain(useUserApplications: Bool) -> Domain {
        useUserApplications ? .userDomainMask : .localDomainMask
    }

    static func collisionDomains(useUserApplications: Bool) -> [Domain] {
        var search: [Domain] = [.localDomainMask]
        if useUserApplications { search.append(.userDomainMask) }
        return search
    }

    static func collisionURLs(for appURL: URL, useUserApplications: Bool,
                              fileManager: FileManager = .default) -> [URL]? {
        let domains = collisionDomains(useUserApplications: useUserApplications)
        let folders = domains.compactMap { fileManager.urls(for: .applicationDirectory, in: $0).first }
        guard domains.count == folders.count else { return nil }
        return destinationURLs(for: appURL, applicationsURLs: folders)
    }

    static func destinationURLs(for appURL: URL, applicationsURLs: [URL]) -> [URL]? {
        guard !applicationsURLs.isEmpty else { return nil }
        var result = [URL]()
        for root in applicationsURLs {
            guard let target = destinationURL(for: appURL, applicationsURL: root) else { return nil }
            result.append(target)
        }
        return result
    }

    static func destinationURL(for appURL: URL, applicationsURL: URL) -> URL? {
        let name = appURL.lastPathComponent
        guard appURL.isFileURL, applicationsURL.isFileURL, appURL.pathExtension.lowercased() == "app",
              name.first != ".", name.rangeOfCharacter(from: .controlCharacters) == nil,
              applicationsURL.hasDirectoryPath else { return nil }
        let root = applicationsURL.standardizedFileURL
        let proposed = root.appendingPathComponent(name, isDirectory: true)
        guard proposed.deletingLastPathComponent().path == root.path,
              (try? FileManager.default.destinationOfSymbolicLink(atPath: proposed.path)) == nil else { return nil }
        return proposed
    }

    static func displayName(preferred: String?, appURL: URL) -> String {
        let delimiters = CharacterSet.whitespacesAndNewlines.union(.controlCharacters)
        for suggestion in [preferred, appURL.deletingPathExtension().lastPathComponent].compactMap({ $0 }) {
            let title = suggestion.components(separatedBy: delimiters).filter { !$0.isEmpty }.joined(separator: " ")
            if !title.isEmpty { return String(title.prefix(80)) }
        }
        return "Application"
    }
}
