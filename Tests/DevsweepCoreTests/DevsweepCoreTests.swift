import XCTest
@testable import DevsweepCore

final class StaleTests: XCTestCase {
    var root: String!
    let old = Date().addingTimeInterval(-200 * 86_400)

    override func setUpWithError() throws {
        root = NSTemporaryDirectory() + "devsweep-stale-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(atPath: root)
    }

    func makeProject(_ name: String, sourceDate: Date, manifestDate: Date) throws -> String {
        let fm = FileManager.default
        let proj = "\(root!)/\(name)"
        try fm.createDirectory(atPath: "\(proj)/node_modules/pkg", withIntermediateDirectories: true)
        try fm.createDirectory(atPath: "\(proj)/src", withIntermediateDirectories: true)
        fm.createFile(atPath: "\(proj)/package.json", contents: Data("{}".utf8))
        fm.createFile(atPath: "\(proj)/src/index.ts", contents: Data())
        try fm.setAttributes([.modificationDate: manifestDate], ofItemAtPath: "\(proj)/package.json")
        try fm.setAttributes([.modificationDate: sourceDate], ofItemAtPath: "\(proj)/src/index.ts")
        return proj
    }

    func testFindsDependenciesOfUntouchedProjects() throws {
        let proj = try makeProject("old", sourceDate: old, manifestDate: old)
        XCTAssertEqual(Stale.find(in: root, days: 60), ["\(proj)/node_modules"])
    }

    func testKeepsProjectsWithRecentSource() throws {
        _ = try makeProject("active", sourceDate: Date(), manifestDate: old)
        XCTAssertEqual(Stale.find(in: root, days: 60), [])
    }

    func testKeepsProjectsWithRecentManifest() throws {
        _ = try makeProject("installed", sourceDate: old, manifestDate: Date())
        XCTAssertEqual(Stale.find(in: root, days: 60), [])
    }
}

final class WorktreeTests: XCTestCase {
    var root: String!
    var repo: String { "\(root!)/repo" }

    override func setUp() async throws {
        root = NSTemporaryDirectory() + "devsweep-wt-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: repo, withIntermediateDirectories: true)
        try await git(repo, "init", "-b", "main")
        FileManager.default.createFile(atPath: "\(repo)/.gitignore", contents: Data(".env\n".utf8))
        try await git(repo, "add", ".")
        try await git(repo, "commit", "-m", "init")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(atPath: root)
    }

    @discardableResult
    func git(_ dir: String, _ args: String...) async throws -> String {
        try await Shell.check("git", ["-C", dir, "-c", "user.name=t", "-c", "user.email=t@t"] + args)
    }

    func addWorktree(_ name: String, _ args: String...) async throws -> Worktree {
        try await Shell.check("git", ["-C", repo, "worktree", "add"] + args + ["\(root!)/\(name)"])
        let list = Worktrees.parse(try await git(repo, "worktree", "list", "--porcelain"))
        return try XCTUnwrap(list.first { $0.path.hasSuffix("/\(name)") })
    }

    func testCleanWorktreeOnBranchIsRemovable() async throws {
        let wt = try await addWorktree("feature", "-b", "feature")
        XCTAssertEqual(wt.branch, "refs/heads/feature")
        let removable = await Worktrees.isRemovable(repo: repo, wt)
        XCTAssertTrue(removable)
    }

    func testWorktreeWithUntrackedFileIsKept() async throws {
        let wt = try await addWorktree("dirty", "-b", "dirty")
        FileManager.default.createFile(atPath: "\(wt.path)/notes.txt", contents: Data())
        let removable = await Worktrees.isRemovable(repo: repo, wt)
        XCTAssertFalse(removable)
    }

    func testWorktreeWithIgnoredEnvFileIsKept() async throws {
        let wt = try await addWorktree("secrets", "-b", "secrets")
        FileManager.default.createFile(atPath: "\(wt.path)/.env", contents: Data("KEY=1".utf8))
        let removable = await Worktrees.isRemovable(repo: repo, wt)
        XCTAssertFalse(removable)
    }

    func testDetachedWorktreeWithCommitOnNoBranchIsKept() async throws {
        let wt = try await addWorktree("detached", "--detach")
        try await git(wt.path, "commit", "--allow-empty", "-m", "lost")
        let list = Worktrees.parse(try await git(repo, "worktree", "list", "--porcelain"))
        let moved = try XCTUnwrap(list.first { $0.path == wt.path })
        let removable = await Worktrees.isRemovable(repo: repo, moved)
        XCTAssertFalse(removable)
    }

    func testFindListsOnlyRemovableWorktrees() async throws {
        _ = try await addWorktree("clean", "-b", "clean")
        let dirty = try await addWorktree("dirty", "-b", "dirty")
        FileManager.default.createFile(atPath: "\(dirty.path)/notes.txt", contents: Data())
        let found = await Worktrees.find(in: root)
        XCTAssertEqual(found.removable.map { ($0.path as NSString).lastPathComponent }, ["clean"])
        XCTAssertEqual(found.kept, 1)
    }
}

final class FilesTests: XCTestCase {
    func testEmptyDirKeepsTheFolder() async throws {
        let fm = FileManager.default
        let dir = NSTemporaryDirectory() + "devsweep-cache-\(UUID().uuidString)"
        try fm.createDirectory(atPath: "\(dir)/sub", withIntermediateDirectories: true)
        fm.createFile(atPath: "\(dir)/a.bin", contents: Data(count: 10))
        defer { try? fm.removeItem(atPath: dir) }

        await FS.emptyDir(dir, log: nil)

        XCTAssertTrue(fm.fileExists(atPath: dir))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: dir), [])
    }
}

final class DockerTests: XCTestCase {
    func testParsesDockerSizes() {
        XCTAssertEqual(Docker.parseSize("1.2GB (50%)"), 1_200_000_000)
        XCTAssertEqual(Docker.parseSize("512kB"), 512_000)
        XCTAssertEqual(Docker.parseSize("0B"), 0)
        XCTAssertEqual(Docker.parseSize(""), 0)
    }
}

final class PnpmTests: XCTestCase {
    var root: String!

    override func setUpWithError() throws {
        root = (NSTemporaryDirectory() as NSString).standardizingPath + "/devsweep-pnpm-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(atPath: root)
    }

    func makeProject(_ name: String, modulesYaml: String) throws {
        let dir = "\(root!)/projects/\(name)/node_modules"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try modulesYaml.write(toFile: "\(dir)/.modules.yaml", atomically: true, encoding: .utf8)
    }

    func testReadsStoreDirWrittenAsYamlOrJson() throws {
        try makeProject("yaml", modulesYaml: "layoutVersion: 5\nstoreDir: /store/v10\nvirtualStoreDir: .pnpm\n")
        try makeProject("json", modulesYaml: "{\n  \"layoutVersion\": 5,\n  \"storeDir\": \"/store/v3\",\n}")
        let used = Pnpm.storesInUse(in: "\(root!)/projects")
        XCTAssertEqual(used["/store/v10"], ["\(root!)/projects/yaml"])
        XCTAssertEqual(used["/store/v3"], ["\(root!)/projects/json"])
    }

    func testOffersOnlyOldStoresNoProjectUses() {
        let unused = Pnpm.unusedOldStores(all: ["/store/v3", "/store/v10", "/store/v11"], current: "/store/v11",
                                          inUse: ["/store/v10": ["/projects/app"]])
        XCTAssertEqual(unused, ["/store/v3"])
    }
}
