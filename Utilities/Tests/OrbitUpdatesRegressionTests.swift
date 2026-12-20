// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// YQ modification 2026-12-20: Exercise Mac update and media decisions with local fixtures.

import CoreGraphics
import Foundation

enum OrbitUpdatesRegressionTests {
    static func run(_ suite: TestSuite) {
        releaseOrdering(suite)
        feeds(suite)
        catalog(suite)
        media(suite)
    }

    private static func releaseOrdering(_ suite: TestSuite) {
        typealias Candidate = UpdateServiceSupport.ReleaseCandidate
        func release(_ version: String, _ name: String, beta: Bool = false) -> Candidate {
            Candidate(tagName: version, isPrerelease: beta, isDraft: false,
                      dmgURL: URL(string: "https://example.org/test.dmg"), dmgExpectedBytes: nil, body: name)
        }
        let candidates = [release("v2.3+abc", "first"), release("2.3.0", "second"),
                          release("2.4-rc-a.3", "preview"), release("3", "flagged", beta: true)]
        suite.expect(UpdateServiceSupport.selectUpdate(from: candidates, currentVersion: "dev",
                                                       includeBetas: false)?.body == "first",
                     "Equal stable tags keep feed order when the local version is unknown")
        suite.expect(UpdateServiceSupport.selectUpdate(from: candidates, currentVersion: "2.4-rc-a.4",
                                                       includeBetas: true)?.body == "flagged",
                     "The prerelease flag can identify a preview without a tag suffix")
        suite.expect(UpdateServiceSupport.SemanticVersion(raw: "v1.x.7-rc-fix..02+build")?.description == "1.7.0-rc-fix.2",
                     "Legacy numeric fields and hyphenated preview labels retain their ordering")
    }

    private static func feeds(_ suite: TestSuite) {
        typealias Feed = AppUpdateFeedSupport
        let configuration = "provider: generic\nurl: 'https://example.org/a''b'\nchannel: latest # public"
        suite.expect(Feed.feed(info: [:], configuration: configuration)?.url.path == "/a'b/latest-mac.yml",
                     "A quoted URL and a trailing channel comment form one public manifest")
        suite.expect(Feed.feed(info: [:], configuration: configuration + "\nchannel: latest") == nil,
                     "Repeated scalar keys invalidate the configuration")
        suite.expect(Feed.feed(info: [:], configuration: configuration + "\nrequestHeaders:") == nil,
                     "An empty header option still prevents a request")
        let xml = """
        <rss xmlns:s="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel>
        <item><enclosure s:version="99" s:deltaFrom="5" url="https://example.org/patch"/></item>
        <item><enclosure s:version="10" url="https://example.org/update"/>
        <s:version><![CDATA[12]]></s:version><s:shortVersionString>2.0</s:shortVersionString>
        <s:minimumSystemVersion>14</s:minimumSystemVersion><s:maximumSystemVersion>14.5</s:maximumSystemVersion></item>
        <item><s:version>12</s:version><link>https://example.org/page</link></item>
        </channel></rss>
        """
        let good = AppUpdatesSupport.InstalledApp(name: "Sample", bundleID: "org.example.sample",
            path: "/Sample.app", version: "2.0", isFromAppStore: false, buildVersion: "9")
        let unknown = AppUpdatesSupport.InstalledApp(name: "Other", bundleID: "org.example.other",
            path: "/Other.app", version: "2.0", isFromAppStore: false, buildVersion: "9b")
        let result = Feed.findings(loadResult: .data(Data(xml.utf8)), format: .appcast, apps: [good, unknown],
                                   operatingSystemVersion: "14.5", kernelVersion: "23", architecture: "arm64")
        suite.expect(!result.complete && result.checkedPaths == [good.path] && result.uncheckedPaths == [unknown.path],
                     "One incomparable build leaves the rest of a shared feed usable")
        suite.expect(result.items.map(\.versionSummary) == ["2.0 (9) → 2.0 (12)"],
                     "Direct version metadata overrides enclosure defaults and the first matching build wins ties")
    }

    private static func catalog(_ suite: TestSuite) {
        typealias Apps = AppUpdatesSupport
        let digits = String(repeating: "9", count: 32)
        suite.expect(Apps.compare("01b00\(digits).0", "1B\(digits)") == .orderedSame
                     && Apps.compare("1B\(digits)", "1b1\(digits)") == .orderedAscending,
                     "Mixed case numeric suffixes compare past machine integer limits")
        let json = """
        [{"token":"one","version":"3","artifacts":[
        {"app":["Original.app",{"target":"Tools/New.app"}]},
        {"uninstall":[{"quit":"org.example.one","delete":["/Applications/New.app","/Applications/Aux.app"]}]}]}]
        """
        let entry = Apps.parseOnlineCatalog(Data(json.utf8))?.first
        suite.expect(entry?.appNames == ["New.app", "Aux.app"] && entry?.bundleIDs == ["org.example.one"],
                     "Renamed and removed artifacts share a stable list of bundle names")
        let payload = """
        {"results":{"1":{"deviceFamilies":["mac"],"bundleId":"sample","minimumOSVersion":"13","offers":[
        {"assets":[{"flavor":"other"}],"version":{"display":"20"}},
        {"assets":[{"flavor":"macSoftware"}],"version":{"display":"9"}},
        {"assets":[{"flavor":"macSoftware"}],"version":{"display":"10"}}]}}}
        """
        let store = Apps.storeMetadataResponse(Data(payload.utf8), statusCode: 200)
        suite.expect(store["sample"]?.version == "10", "Only Mac offers compete for the newest display version")
    }

    private static func media(_ suite: TestSuite) {
        let extent = CGRect(x: -30, y: 16, width: 201, height: 400)
        let layout = MediaImageProcessing.indexedLayout(extent: extent, maximumDimension: 200)
        suite.expect(layout?.bounds == CGRect(x: 0, y: 0, width: 101, height: 200)
                     && layout.map { extent.origin.applying($0.transform) } == .zero,
                     "Indexed image transforms translate the oriented origin before scaling and rounding")
        suite.expect(MediaImageProcessing.indexedLayout(extent: extent, maximumDimension: 0) == nil
                     && MediaImageProcessing.indexedLayout(extent: .zero, maximumDimension: 100) == nil,
                     "Empty image extents and nonpositive indexed limits cannot be rendered")

        let source = CGSize(width: 60, height: 180)
        let target = CGSize(width: 90, height: 45)
        let fit = MediaImageResizeMode.exact(width: 90, height: 45, mode: .fit)
        let fill = MediaImageResizeMode.exact(width: 90, height: 45, mode: .fill)
        suite.expect(MediaSupport.imageDecodeMaxPixel(sourceSize: source, targetSize: target, resizeMode: fit) == 45
                     && MediaSupport.imageDecodeMaxPixel(sourceSize: source, targetSize: target, resizeMode: fill) == 180,
                     "Portrait fill caps decoding at native size while fit can subsample")
        let name = MediaImageRenamePattern("{name}-{counter:03}-{index:06}-{ext}").outputBaseName(
            for: URL(fileURLWithPath: "/.Frame{width}.tiff"), index: 0, size: source, format: .jpeg)
        suite.expect(name == "Frame60-001-000001-jpg", "The original name expands before dimension and counter tokens")
        let logo = MediaImageWatermark(kind: .textAndLogo, text: "sample", logoPath: "/fixtures/logo.png")
        let options = MediaImageOptions(quality: 1, maxDimension: 800, format: .png, stripMetadata: true, watermark: logo)
        let profile = MediaImageProfile(id: "one", name: "Sample", options: options)
        func encode(_ list: [MediaImageProfile]) -> String {
            String(decoding: (try? JSONEncoder().encode(list)) ?? Data(), as: UTF8.self)
        }
        let local = encode([profile])
        let portable = MediaSupport.portableImageProfiles(local) ?? ""
        let duplicate = encode([profile, profile])
        suite.expect(!portable.isEmpty && !portable.contains("logo.png")
                     && MediaSupport.restoringProfileLogos(portable, local: duplicate) == portable,
                     "An ambiguous local ID cannot supply a logo")
        let restored = MediaSupport.restoringProfileLogos(portable, local: local)
        let decoded = try? JSONDecoder().decode([MediaImageProfile].self, from: Data(restored.utf8))
        suite.expect(decoded == [profile], "A unique local ID restores the original logo and watermark mode")
    }
}
