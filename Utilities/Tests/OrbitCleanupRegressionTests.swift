// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import Foundation

enum OrbitCleanupRegressionTests {
    static func run(_ suite: TestSuite) {
        let env = HomebrewEnvironment.dumpMarker
        let dump = Data("\(env)noise=1\0\(env)A=1\0bad-key=x\0B=\0A=a=b\nc\0".utf8)
        suite.expect(HomebrewEnvironment.parse(nullSeparated: dump) == ["A": "a=b\nc", "B": ""],
                     "only valid exports after the last shell marker survive, including empty values")
        let mixed = #"""
        warning {"other":1}
        {"formulae":[{"name":"editor","desc":"}\"{","installed":[{"installed_on_request":false,"version":"1"},{"installed_on_request":true,"version":"2"}]}]}
        """#
        let info = try? HomebrewParser.parseInfoCommandOutput(mixed).first
        suite.expect(info?.installedVersion == "1, 2" && info?.installedOnRequest == true,
                     "quoted braces and earlier diagnostic objects do not mask multiple receipts")
        let casks = #"""
        {"casks":[{"installed":"1","token":"draw","artifacts":[{"app":["/Apps/A.app",{"target":"/Apps/B.app"},"/Apps/A.app"]}]}]}
        """#
        let record = try? HomebrewParser.parseInstalledCaskRecords(casks).first
        suite.expect(record?.appFileNames == ["B.app"] && record?.appPaths == ["/Apps/B.app", "/Apps/A.app"],
                     "renaming a cask preserves ownership paths without duplicate filenames")
        let root = HomebrewPackage(kind: .cask, name: "paint", displayName: "Paint", requires: ["lib"])
        let lib = HomebrewPackage(kind: .formula, name: "tap/lib", displayName: "Library",
                                  installedOnRequest: false, requires: ["lib"])
        let orphan = HomebrewPackage(kind: .formula, name: "unused", displayName: "Unused", installedOnRequest: false)
        let graph = HomebrewDependencyGraph.fold([lib, orphan], installed: [root, lib, orphan])
        suite.expect(graph.rows == [lib] && graph.orphans == [orphan] && graph.dependencies.isEmpty,
                     "a self-cycle under a filtered cask stays visible without absorbing orphans")
        let counts = Data(#"{"formulae":{"foo":[{"formula":"foo","count":0},{"count":9}],"bar":[{"count":"1,100"},{"count":1}]}}"#.utf8)
        let popular = try? HomebrewAnalytics.parse(counts, kind: .formula)
        suite.expect(popular?["foo"] == nil && popular?["bar"]?.count == 1101,
                     "zero exact counts suppress variants, missing exact counts sum them")
        let output = "==> -> first\r## 55%\n$ brew\n-> second\n==> third\nfourth"
        suite.expect(HomebrewProgressParser.visibleError(from: output) == "second\nthird\nfourth"
                     && HomebrewProgressParser.activity(in: output) == "fourth",
                     "activity and error excerpts share filtering and marker handling")
        let id = UninstallerSupport.identity(bundleIDs: ["org.demo", "org.demo.paint"], displayNames: ["Paint Beta"])
        let tree = [UninstallerSupport.DirListing(name: "Paint", children: [
            .init(name: "aux", children: [], bundleIdentifier: "org.demo.paint"),
            .init(name: "org.demo.paint.extra", children: [])])]
        let hits = UninstallerSupport.leftoverHitRecords(listings: tree, identity: id, extraChildDepth: 1)
        suite.expect(hits.map(\.path) == ["Paint/aux", "Paint/org.demo.paint.extra"]
                     && hits.map(\.confidence) == [.exact, .related] && hits.first?.bundleIdentifier == "org.demo.paint",
                     "specific children supersede related folders and exact metadata outranks prefixes")
        suite.expect(UninstallerSupport.leftoverMatch("org.demo.paint.plist", identity: id) == .exact
                     && UninstallerSupport.leftoverMatch("../org.demo.paint", identity: id) == .none,
                     "nested identifiers keep exact priority and path traversal remains ineligible")
        let long = UninstallerSupport.identity(bundleIDs: Set((0..<25).map { "org.demo.p\($0)" }),
                                                displayNames: (0..<20).map { "Package\($0)" })
        let clauses = UninstallerSupport.leftoverSpotlightExpression(identity: long)?.components(separatedBy: " || ") ?? []
        suite.expect(clauses.count == 24 && clauses.filter { $0.contains("org.demo.") }.count == 16,
                     "Spotlight reserves eight terms for names when identifier capacity is reached")
        let stamp = Data([7, 7, 1] + Array(repeating: UInt8(0), count: 7) + [0, 101, 205, 29] + [0, 0, 0, 0])
        suite.expect(CleanerSupport.lastUsedDate(fromAttribute: stamp.dropFirst(2))?.timeIntervalSince1970 == 1.5,
                     "a sliced last-use attribute retains its little-endian fractional timestamp")
        suite.expect(CleanerSupport.containsUUIDComponent("x12345678-ABcd-0000-ffff-0123456789ABy")
                     && !CleanerSupport.looksLikeBundleID("org..demo"),
                     "embedded identifiers and empty bundle components are distinct")
        suite.expect(CleanerPolicy.isExcludedCacheEntry("org.demo", audioPluginIDs: ["org.demo.synth"])
                     && !CleanerPolicy.precheckCacheEntry("org.demo", audioPluginIDs: ["org.demo.synth"]),
                     "a parent cache of an installed plugin is hidden and unchecked")
        let family: [(pid: pid_t, ppid: pid_t)] = [(4, 2), (2, 1), (3, 1), (4, 3), (1, 4)]
        suite.expect(KillProcessSupport.descendants(of: 1, parents: family) == [2, 3, 4],
                     "duplicate, cyclic process snapshots preserve breadth-first order")
        let socket = PortManagerEntry(port: 8080, protocolName: "TCP", address: "[::]:8080",
                                      pid: 2, processName: "demo", startedAt: nil)
        suite.expect(PortManagerSupport.listensOnAllInterfaces(socket.address)
                     && PortManagerSupport.browserURL(for: socket)?.absoluteString == "http://[::1]:8080",
                     "IPv6 wildcard listeners open on the IPv6 loopback address")
        let updateText = #"""
        {"formulae":[{"name":"skip"}]}
        {"formulae":[{"name":"lib","current_version":"3","installed_versions":["1","2"]}],"casks":[]}
        """#
        let updates = try? HomebrewParser.parseOutdatedCommandOutput(updateText)
        suite.expect(updates?["formula:lib"]?.versionSummary == "1, 2 -> 3",
                     "outdated output skips diagnostic inventories lacking version fields")
        let rates = Data(#"{"items":[{"cask":"z","count":"12"},{"cask":"a","count":10},{"cask":"a","count":2}]}"#.utf8)
        let ranks = try? HomebrewAnalytics.parse(rates, kind: .cask, days: 90)
        suite.expect(ranks?["a"] == HomebrewPopularity(count: 12, rank: 1, days: 90) && ranks?["z"]?.rank == 2,
                     "flat cask counts accumulate and ties sort by token")
        suite.expect(CleanerSupport.bundleIDCandidate(fromEntryName: "group.ABC1234567.org.demo.Service.PLIST")
                     == "org.demo.Service", "one payload suffix and shared wrappers leave the owner intact")
        let jobs = CleanerSupport.executablePaths(inLaunchPlist: [
            "Program": "/bin/a", "ProgramArguments": ["/bin/b", "/unused"], "BundleProgram": "relative"
        ])
        suite.expect(jobs == ["/bin/a", "/bin/b"], "job attribution uses only the absolute program and first argument")
        let group = UninstallerSupport.identity(bundleIDs: ["org.demo"], displayNames: ["Paint"],
                                                groupIDs: ["org.demo.shared"])
        let scoped = UninstallerSupport.spotlightIdentity(for: "/Library/Group Containers/Paint", identity: group)
        suite.expect(UninstallerSupport.leftoverMatch("org.demo.shared", identity: scoped) == .exact
                     && UninstallerSupport.leftoverMatch("Paint", identity: scoped) == .none,
                     "group containers require the signed group identity even for recognised names")
    }
}
