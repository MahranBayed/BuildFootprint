import Foundation
import XCTest
@testable import FootprintCore

final class RepositoryTests: XCTestCase {
    private struct Fixture {
        let root: URL

        func file(_ name: String, _ content: String) throws {
            let url = root.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try Data(content.utf8).write(to: url)
        }

        func store(_ name: String, branch: String = "main") throws {
            try file(name + "/HEAD", "ref: refs/heads/\(branch)\n")
            try file(name + "/objects/pack/sample.pack", String(repeating: "a", count: 8_192))
        }

        func register(_ name: String, at target: String) throws {
            let admin = "Primary/.git/worktrees/" + name
            try file(admin + "/HEAD", "ref: refs/heads/topic/\(name)\n")
            try file(admin + "/commondir", "../..\n")
            try file(admin + "/gitdir", target + "/.git\n")
        }
    }

    private func fixture() throws -> Fixture {
        let temporary = canonical(FileManager.default.temporaryDirectory.path)
        let folder = URL(fileURLWithPath: temporary, isDirectory: true).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }
        return Fixture(root: folder)
    }

    private func total(_ repositories: [Repository]) -> Usage {
        repositories.reduce(.zero) { total, repo in
            total + repo.shared + repo.worktrees.reduce(.zero) { $0 + $1.usage }
        }
    }

    func testDataVolumeAliasesOnlyUseObservedPaths() {
        for direct in ["/Users/sample/Root/.git/worktrees/Second", "/Volumes/External/Second/.git"] {
            let data = "/System/Volumes/Data" + direct
            XCTAssertEqual(RepositoryInspector.indexedPath(direct) { $0 == data }, data)
            XCTAssertEqual(RepositoryInspector.indexedPath(data) { $0 == direct }, direct)
            XCTAssertEqual(RepositoryInspector.indexedPath(direct) { _ in true }, direct)
            XCTAssertEqual(RepositoryInspector.indexedPath(direct) { _ in false }, direct)
        }
    }

    func testSharedStoreCountedOnceWithoutChangingFiles() throws {
        let f = try fixture()
        try f.store("Primary/.git")
        try f.file("Primary/document", "first")
        try f.register("Second", at: "../../../../Second")
        try f.file("Primary/.git/worktrees/Second/locked", "read only")
        try f.file("Second/.git", "gitdir: ../Primary/.git/worktrees/Second\n")
        try f.file("Second/document", "second")
        let files = try FileManager.default.subpathsOfDirectory(atPath: f.root.path).sorted()
        let head = f.root.appendingPathComponent("Primary/.git/worktrees/Second/HEAD")
        let before = try head.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        let inventory = try Inventory.scan(roots: [f.root.path])
        let repos = try RepositoryInspector.inspect(inventory)
        XCTAssertEqual(repos.count, 1)
        let repo = try XCTUnwrap(repos.first)
        let root = try XCTUnwrap(inventory.roots.first)
        XCTAssertEqual(repo.path, root + "/Primary")
        XCTAssertEqual(repo.shared, inventory.usage(root + "/Primary/.git"))
        XCTAssertEqual(repo.worktrees.map(\.branch), ["main", "topic/Second"])
        XCTAssertEqual(repo.worktrees.map(\.status), ["Main", "Linked · Locked"])
        XCTAssertEqual(repo.worktrees.first?.usage.logical, 5)
        XCTAssertEqual(total(repos), inventory.usage(root))
        let fresh = URL(fileURLWithPath: head.path)
        XCTAssertEqual(try fresh.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, before)
        XCTAssertEqual(try String(contentsOf: fresh, encoding: .utf8), "ref: refs/heads/topic/Second\n")
        XCTAssertEqual(try FileManager.default.subpathsOfDirectory(atPath: f.root.path).sorted(), files)
    }

    func testStaleAndMovedRegistrationsDoNotClaimUnrelatedFolders() throws {
        let f = try fixture()
        try f.store("Primary/.git")
        try f.register("new", at: f.root.path + "/Former")
        try f.file("New/.git", "gitdir: \(f.root.path)/Primary/.git/worktrees/new\n")
        try f.file("Primary/.git/worktrees/new/HEAD", String(repeating: "e", count: 40))
        try f.register("missing", at: f.root.path + "/Gone")
        try f.register("outside", at: f.root.deletingLastPathComponent().appendingPathComponent("Elsewhere").path)
        try f.register("conflict", at: f.root.path + "/Unrelated")
        try f.file("Unrelated/important", "foreign")
        let inventory = try Inventory.scan(roots: [f.root.path])
        let repo = try XCTUnwrap(try RepositoryInspector.inspect(inventory).first)
        let byName = Dictionary(uniqueKeysWithValues: repo.worktrees.map { (URL(fileURLWithPath: $0.path).lastPathComponent, $0) })
        XCTAssertEqual(byName["New"]?.status, "Linked · Moved or copied · Detached HEAD")
        XCTAssertNil(byName["New"]?.branch)
        XCTAssertEqual(byName["Gone"]?.status, "Missing or unreadable")
        XCTAssertEqual(byName["Elsewhere"]?.status, "Outside scan")
        XCTAssertEqual(byName["Unrelated"]?.status, "Registration mismatch")
        XCTAssertEqual(byName["Unrelated"]?.usage, .zero)
        let root = try XCTUnwrap(inventory.roots.first)
        XCTAssertEqual(total([repo]) + inventory.usage(root + "/Unrelated"), inventory.usage(root))
    }

    func testSubmoduleAndNestedCheckoutHaveDisjointTotals() throws {
        let f = try fixture()
        try f.store("Root/.git")
        try f.store("Root/.git/modules/Library", branch: "library")
        try f.file("Root/Library/.git", "gitdir: ../.git/modules/Library")
        try f.file("Root/Library/source", "library source")
        try f.store("Root/Separate/.git", branch: "nested")
        try f.file("Root/Separate/source", "another source")
        try f.file("Root/source", "abc")
        let inventory = try Inventory.scan(roots: [f.root.path])
        let repos = try RepositoryInspector.inspect(inventory)
        XCTAssertEqual(repos.count, 3)
        XCTAssertEqual(repos.first?.worktrees.first?.usage.logical, 3)
        XCTAssertEqual(repos.flatMap(\.worktrees).compactMap(\.branch), ["main", "library", "nested"])
        XCTAssertEqual(total(repos), inventory.usage(try XCTUnwrap(inventory.roots.first)))
    }

    func testBareRepoAndMetadataBeyondScope() throws {
        let f = try fixture()
        try f.store("Included/Store.git")
        try f.store("Elsewhere/.git", branch: "outside")
        try f.file("Included/Linked/.git", "gitdir: ../../Elsewhere/.git/worktrees/Linked")
        try f.file("Elsewhere/.git/worktrees/Linked/HEAD", "ref: refs/heads/outside")
        try f.file("Elsewhere/.git/worktrees/Linked/commondir", "../..")
        let inventory = try Inventory.scan(roots: [f.root.path + "/Included"])
        let repos = try RepositoryInspector.inspect(inventory)
        XCTAssertEqual(repos.count, 2)
        let bare = try XCTUnwrap(repos.first { $0.path.hasSuffix("/Store.git") })
        XCTAssertTrue(bare.worktrees.isEmpty)
        let linked = try XCTUnwrap(repos.flatMap(\.worktrees).first)
        XCTAssertTrue(linked.status.contains("metadata unavailable"))
        XCTAssertNil(linked.branch)
        XCTAssertEqual(total(repos), inventory.usage(try XCTUnwrap(inventory.roots.first)))
    }
}
