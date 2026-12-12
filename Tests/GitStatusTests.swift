import XCTest

@MainActor
final class GitStatusTests: XCTestCase {
    func testCleanBranchWithUpstream() {
        let status = GitStatus(porcelain: "## main...origin/main [ahead 1]\n")
        XCTAssertEqual(status, GitStatus(branch: "main", isDirty: false))
    }

    func testDirtyWhenAnyFileListed() {
        let status = GitStatus(porcelain: "## feature\n M Sources/a.swift\n?? new.txt\n")
        XCTAssertEqual(status, GitStatus(branch: "feature", isDirty: true))
    }

    func testDetachedHead() {
        XCTAssertEqual(GitStatus(porcelain: "## HEAD (no branch)\n")?.branch, "detached")
    }

    func testNoCommitsYet() {
        XCTAssertEqual(GitStatus(porcelain: "## No commits yet on main\n")?.branch, "main")
    }

    func testNotARepositoryOutputIsNil() {
        XCTAssertNil(GitStatus(porcelain: ""))
        XCTAssertNil(GitStatus(porcelain: "fatal: not a git repository\n"))
    }

    // MARK: Untrusted repositories

    private func makeRepository() throws -> (repo: URL, sentinels: URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let repo = root.appendingPathComponent("repo")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        try shell(
            "git init -q -b main && git config user.email t@t && git config user.name t && echo a > f.txt && git add . && git commit -q -m init", in: repo)
        return (repo, root)
    }

    @discardableResult
    private func shell(_ command: String, in directory: URL) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", command]
        process.currentDirectoryURL = directory
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }

    func testReadsRealRepository() throws {
        let (repo, _) = try makeRepository()
        XCTAssertEqual(Git.read(repo.path)?.isDirty, false)
        try shell("echo b > f.txt", in: repo)
        XCTAssertEqual(Git.read(repo.path)?.isDirty, true)
        XCTAssertNotNil(Git.read(repo.path)?.branch)
    }

    func testRepositoryConfigCannotRunCommands() throws {
        let (repo, sentinels) = try makeRepository()
        let fsmonitor = sentinels.appendingPathComponent("fsmonitor-ran").path
        let clean = sentinels.appendingPathComponent("clean-ran").path
        let process = sentinels.appendingPathComponent("process-ran").path
        // Everything is committed before the traps are set, so only the read
        // under test can trigger them.
        try shell(
            """
            echo x > notes.md && git add notes.md && git commit -q -m notes
            git config core.fsmonitor 'touch \(fsmonitor); false'
            git config filter.evil.clean 'touch \(clean); cat'
            git config filter.sneaky.process 'touch \(process); false'
            echo '*.txt filter=evil' > .gitattributes
            echo '*.md filter=sneaky' > .git/info/attributes
            echo y > notes.md && echo b > f.txt
            """, in: repo)

        let status = Git.read(repo.path)

        XCTAssertEqual(status?.isDirty, true, "status still works")
        for sentinel in [fsmonitor, clean, process] {
            XCTAssertFalse(FileManager.default.fileExists(atPath: sentinel), "\(sentinel) was executed")
        }
    }

    func testFilterOverrides() {
        let overrides = Git.filterOverrides([
            "user.name", "filter.lfs.clean", "filter.lfs.smudge", "filter.lfs.process", "filter.lfs.required",
            "filter.x=y.clean", "filter.a.b.process",
        ])
        XCTAssertEqual(
            overrides.map(\.key),
            [
                "filter.lfs.clean", "filter.lfs.process", "filter.lfs.required",
                "filter.x=y.clean", "filter.x=y.process", "filter.x=y.required",
                "filter.a.b.clean", "filter.a.b.process", "filter.a.b.required",
            ])
        XCTAssertEqual(Set(overrides.map(\.value)), ["", "false"])
    }

    /// git splits `-c key=value` at the first `=`, so a filter whose name
    /// contains one would escape an override passed that way.
    func testFilterNameWithEqualsCannotRunCommands() throws {
        let (repo, sentinels) = try makeRepository()
        let clean = sentinels.appendingPathComponent("clean-ran").path
        try shell(
            """
            git config 'filter.x=y.clean' 'touch \(clean); cat'
            echo '* filter=x=y' > .gitattributes && echo b > f.txt
            """, in: repo)

        XCTAssertEqual(Git.read(repo.path)?.isDirty, true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: clean))
    }

    /// git-lfs marks its filter required, which would make every status fail
    /// once the filter is switched off.
    func testRequiredFilterIsSkippedNotRun() throws {
        let (repo, sentinels) = try makeRepository()
        let clean = sentinels.appendingPathComponent("clean-ran").path
        try shell(
            """
            git config filter.lfs.clean 'touch \(clean); cat'
            git config filter.lfs.required true
            echo '*.txt filter=lfs' > .gitattributes && echo b > f.txt
            """, in: repo)

        XCTAssertEqual(Git.read(repo.path)?.isDirty, true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: clean))
    }

    func testUnreadableConfigSkipsStatus() throws {
        let (repo, _) = try makeRepository()
        try shell("printf '[broken' >> .git/config && echo b > f.txt", in: repo)
        XCTAssertNil(Git.read(repo.path))
    }

    // MARK: Finding the repository

    func testFindsRepositoryFromSubdirectory() throws {
        let (repo, _) = try makeRepository()
        try shell("mkdir -p a/b", in: repo)
        let found = try XCTUnwrap(GitRepository(containing: repo.appendingPathComponent("a/b").path))
        let root = realPath(repo)
        XCTAssertEqual(found, GitRepository(workTree: root, gitDir: root + "/.git", commonDir: root + "/.git"))
        XCTAssertEqual(found.watchedPaths(), [root])
        XCTAssertEqual(found.branch, "main")
    }

    func testLinkedWorktreeHasItsOwnHeadAndSharedRefs() throws {
        let (repo, root) = try makeRepository()
        try shell("git worktree add -q -b feature ../wt", in: repo)
        let worktree = try XCTUnwrap(GitRepository(containing: root.appendingPathComponent("wt").path))
        let main = realPath(repo)
        XCTAssertEqual(worktree.workTree, realPath(root) + "/wt")
        XCTAssertEqual(worktree.gitDir, main + "/.git/worktrees/wt")
        XCTAssertEqual(worktree.commonDir, main + "/.git")
        XCTAssertEqual(Set(worktree.watchedPaths()), [main + "/.git", realPath(root) + "/wt"])
        XCTAssertEqual(worktree.branch, "feature")
        XCTAssertEqual(GitRepository(containing: repo.path)?.branch, "main")
    }

    func testRepositoryAtHomeWatchesOnlyGitData() {
        let dotfiles = GitRepository(workTree: "/Users/me", gitDir: "/Users/me/.git", commonDir: "/Users/me/.git")
        XCTAssertEqual(dotfiles.watchedPaths(home: "/Users/me"), ["/Users/me/.git"])
        XCTAssertEqual(dotfiles.watchedPaths(home: "/Users/other"), ["/Users/me"])
    }

    func testRelativeGitdirFile() throws {
        let (repo, root) = try makeRepository()
        try shell("mv .git ../moved.git && echo 'gitdir: ../moved.git' > .git", in: repo)
        let found = try XCTUnwrap(GitRepository(containing: repo.path))
        XCTAssertEqual(found.gitDir, realPath(root) + "/moved.git")
        XCTAssertEqual(found.branch, "main")
    }

    func testBranchFromHead() {
        XCTAssertEqual(GitRepository.branch(head: "ref: refs/heads/feature/x"), "feature/x")
        XCTAssertEqual(GitRepository.branch(head: "3f2a9c0e1b7d4a6f8e2c1d0b9a8f7e6d5c4b3a21"), "detached")
        XCTAssertNil(GitRepository.branch(head: "ref: refs/heads/.invalid"), "reftable placeholder")
        XCTAssertNil(GitRepository.branch(head: ""))
    }

    func testOnlyHeadIndexAndRefsMatterInsideGit() {
        let repository = GitRepository(workTree: "/r", gitDir: "/r/.git/worktrees/w", commonDir: "/r/.git")
        for path in [
            "/r/src/a.swift", "/r", "/r/.git/worktrees/w/HEAD", "/r/.git/worktrees/w/index",
            "/r/.git/refs/heads/main", "/r/.git/packed-refs",
        ] {
            XCTAssertTrue(repository.isRelevant(path), path)
        }
        for path in [
            "/r/.git/objects/ab/cdef", "/r/.git/index.lock", "/r/.git/logs/HEAD",
            "/r/.git/worktrees/other/HEAD", "/r/.git/HEAD", "/elsewhere/a", "/rr/a",
        ] {
            XCTAssertFalse(repository.isRelevant(path), path)
        }
    }

    // MARK: Watching

    private func waitUntil(_ condition: () -> Bool, timeout: TimeInterval = 5) {
        let deadline = Date() + timeout
        while !condition(), Date() < deadline {
            RunLoop.main.run(until: Date() + 0.02)
        }
    }

    private func waitForChecks(_ monitor: RepositoryMonitor, _ count: Int, file: StaticString = #filePath, line: UInt = #line) {
        waitUntil { monitor.finishedChecks >= count }
        XCTAssertEqual(monitor.finishedChecks, count, file: file, line: line)
    }

    private func waitForStatus(
        _ client: RepositoryMonitor.Client, _ directory: String, toBe expected: GitStatus,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        waitUntil { client.status(for: directory) == expected }
        XCTAssertEqual(client.status(for: directory), expected, file: file, line: line)
    }

    func testDirtyStateFollowsFileChanges() throws {
        let (repo, _) = try makeRepository()
        let monitor = RepositoryMonitor()
        let client = monitor.client()
        client.watch([repo.path])
        waitUntil { client.status(for: repo.path) != nil }
        XCTAssertEqual(client.status(for: repo.path)?.branch, "main", "branch is known from HEAD")
        waitForChecks(monitor, 1)
        XCTAssertEqual(client.status(for: repo.path), GitStatus(branch: "main", isDirty: false))

        try shell("echo new > untracked.txt", in: repo)
        waitForStatus(client, repo.path, toBe: GitStatus(branch: "main", isDirty: true))

        try shell("rm untracked.txt", in: repo)
        waitForStatus(client, repo.path, toBe: GitStatus(branch: "main", isDirty: false))
    }

    func testBranchSwitchInWorktree() throws {
        let (repo, root) = try makeRepository()
        try shell("git worktree add -q -b feature ../wt", in: repo)
        let worktree = root.appendingPathComponent("wt").path
        let monitor = RepositoryMonitor()
        let client = monitor.client()
        client.watch([repo.path, worktree])
        waitForChecks(monitor, 2)
        XCTAssertEqual(client.status(for: worktree), GitStatus(branch: "feature", isDirty: false))

        try shell("git switch -q -c other", in: root.appendingPathComponent("wt"))
        waitForStatus(client, worktree, toBe: GitStatus(branch: "other", isDirty: false))
        XCTAssertEqual(client.status(for: repo.path)?.branch, "main")
    }

    func testQuietRepositoryIsNotCheckedAgain() throws {
        let (repo, _) = try makeRepository()
        let monitor = RepositoryMonitor()
        let client = monitor.client()
        client.watch([repo.path])
        waitForChecks(monitor, 1)
        RunLoop.main.run(until: Date() + 2)
        XCTAssertEqual(monitor.finishedChecks, 1, "git's own reads must not trigger further checks")
    }

    func testStopsWatchingDirectoriesNoLongerShown() throws {
        let (repo, _) = try makeRepository()
        let monitor = RepositoryMonitor()
        let client = monitor.client()
        client.watch([repo.path])
        waitForChecks(monitor, 1)
        client.watch([])
        XCTAssertNil(client.status(for: repo.path))
        try shell("echo b > f.txt", in: repo)
        RunLoop.main.run(until: Date() + 1.5)
        XCTAssertEqual(monitor.finishedChecks, 1)
    }

    func testDirectoryShownAgainIsWatchedAgainAtOnce() throws {
        let (repo, _) = try makeRepository()
        let monitor = RepositoryMonitor()
        let client = monitor.client()
        client.watch([repo.path])
        waitUntil { client.status(for: repo.path) != nil }
        client.watch([])
        XCTAssertNil(client.status(for: repo.path))
        client.watch([repo.path])
        XCTAssertEqual(client.status(for: repo.path)?.branch, "main", "from the answer already known")
    }

    func testARepositoryShownAgainReadsItsBranchAfresh() throws {
        let (repo, _) = try makeRepository()
        let monitor = RepositoryMonitor()
        let client = monitor.client()
        client.watch([repo.path])
        waitForChecks(monitor, 1)
        client.watch([])
        try shell("git switch -q -c feature", in: repo)
        client.watch([repo.path])
        waitForStatus(client, repo.path, toBe: GitStatus(branch: "feature", isDirty: false))
    }

    func testTheDirectoryJustEnteredIsLookedUpAgain() throws {
        let (repo, root) = try makeRepository()
        let monitor = RepositoryMonitor()
        let client = monitor.client()
        client.watch([repo.path])
        waitForChecks(monitor, 1)
        client.watch([root.path])
        try FileManager.default.removeItem(at: repo.appendingPathComponent(".git"))
        client.directoriesMayHaveChanged()
        client.watch([repo.path])
        waitUntil { client.status(for: repo.path) == nil }
        XCTAssertNil(client.status(for: repo.path), "a terminal entering a directory after its repository went")
    }

    func testOneStalledLookupHoldsUpNoOther() {
        let monitor = RepositoryMonitor(resolve: { directory in
            if directory.hasPrefix("/slow") { Thread.sleep(forTimeInterval: 3) }
            return nil
        })
        let client = monitor.client()
        client.watch(["/slow/mount/project"])
        client.watch(["/slow/mount/project", "/local/project"])
        waitUntil({ monitor.finishedLookups >= 1 }, timeout: 1.5)
        XCTAssertEqual(monitor.finishedLookups, 1)
    }

    func testANestedRepositoryDoesNotWatchTheOuterWhileItIsLookedUp() throws {
        let (repo, _) = try makeRepository()
        let inner = repo.appendingPathComponent("inner")
        try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
        try shell("git init -q -b nested", in: inner)
        let innerPath = inner.path
        let monitor = RepositoryMonitor(resolve: { directory in
            if directory == innerPath { Thread.sleep(forTimeInterval: 1) }
            return GitRepository(containing: directory)
        })
        let client = monitor.client()
        _ = client.name(for: repo.path)
        waitUntil { monitor.finishedLookups >= 1 }
        client.watch([innerPath])
        RunLoop.main.run(until: Date() + 0.5)
        XCTAssertEqual(monitor.finishedChecks, 0, "no git status in the outer repository")
        XCTAssertNil(client.status(for: innerPath), "nor its branch")
        waitUntil { client.status(for: innerPath) != nil }
        XCTAssertEqual(client.status(for: innerPath)?.branch, "nested")
    }

    func testAnUnknownDirectoryIsNamedAfterItsFolderUntilItsRepositoryIsFound() throws {
        let (repo, _) = try makeRepository()
        let sub = repo.appendingPathComponent("sub")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        let client = RepositoryMonitor().client()
        var updates = 0
        client.onUpdate = { updates += 1 }
        client.watch([sub.path])
        XCTAssertEqual(client.name(for: sub.path), "sub", "at once")
        XCTAssertNil(client.status(for: sub.path))
        waitUntil { updates > 0 }
        XCTAssertEqual(client.name(for: sub.path), "repo")
        XCTAssertEqual(client.name(for: sub.appendingPathComponent("deeper").path), "repo", "a directory under a known one, at once")
    }

    func testGitInitIsNoticedAfterADirectoryChange() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let sub = root.appendingPathComponent("project/sub")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let monitor = RepositoryMonitor()
        let client = monitor.client()
        client.watch([sub.path])
        waitUntil { monitor.finishedLookups >= 1 }
        XCTAssertEqual(client.name(for: sub.path), "sub")
        try shell("git init -q -b main", in: root.appendingPathComponent("project"))
        client.watch([sub.path])
        XCTAssertEqual(client.name(for: sub.path), "sub", "the answer stands until something changes directory")
        client.directoriesMayHaveChanged()
        waitUntil { client.status(for: sub.path) != nil }
        XCTAssertEqual(client.name(for: sub.path), "project")
        XCTAssertEqual(client.status(for: sub.path)?.branch, "main")
    }

    func testWindowsOnOneRepositoryShareItsChecks() throws {
        let (repo, _) = try makeRepository()
        let monitor = RepositoryMonitor()
        let first = monitor.client(), second = monitor.client()
        first.watch([repo.path])
        second.watch([repo.path, repo.appendingPathComponent("..").standardized.path])
        waitForChecks(monitor, 1)
        try shell("echo new > untracked.txt", in: repo)
        waitForStatus(second, repo.path, toBe: GitStatus(branch: "main", isDirty: true))
        RunLoop.main.run(until: Date() + 1.5)
        XCTAssertLessThan(monitor.finishedChecks, 4, "one run for both windows each time")
        XCTAssertEqual(first.status(for: repo.path), second.status(for: repo.path))
    }

    func testASlowLookupDoesNotHoldUpAName() {
        let monitor = RepositoryMonitor(resolve: { _ in
            Thread.sleep(forTimeInterval: 2)
            return nil
        })
        let client = monitor.client()
        let started = Date()
        client.watch(["/slow/mount/project"])
        XCTAssertEqual(client.name(for: "/slow/mount/project"), "project")
        XCTAssertLessThan(Date().timeIntervalSince(started), 0.2)
    }

    func testSlowRepositoriesAreCheckedLessOften() {
        XCTAssertEqual(RepositoryMonitor.delay(after: 0.01), 1)
        XCTAssertEqual(RepositoryMonitor.delay(after: 0.5), 5)
        XCTAssertEqual(RepositoryMonitor.delay(after: Git.timeout), 20)
        XCTAssertEqual(RepositoryMonitor.delay(after: 30), 60)
    }

    private func realPath(_ url: URL) -> String {
        let resolved = realpath(url.path, nil)!
        defer { free(resolved) }
        return String(cString: resolved)
    }

    // MARK: Finding git

    func testUsesSystemGitWhenDeveloperToolsHaveIt() {
        let present: Set = ["/Library/Developer/CommandLineTools/usr/bin/git", "/opt/homebrew/bin/git"]
        XCTAssertEqual(Git.findGit(developerDirectory: "/Library/Developer/CommandLineTools", isExecutable: present.contains), "/usr/bin/git")
    }

    func testAvoidsTheInstallPromptWithoutDeveloperTools() {
        let homebrew: Set = ["/opt/homebrew/bin/git"]
        XCTAssertEqual(Git.findGit(developerDirectory: nil, isExecutable: homebrew.contains), "/opt/homebrew/bin/git")
        XCTAssertEqual(
            Git.findGit(developerDirectory: "/Applications/Xcode.app/Contents/Developer", isExecutable: homebrew.contains),
            "/opt/homebrew/bin/git", "a selected directory that was deleted")
        XCTAssertEqual(Git.findGit(developerDirectory: nil, isExecutable: ["/usr/local/bin/git"].contains), "/usr/local/bin/git")
        XCTAssertNil(Git.findGit(developerDirectory: nil, isExecutable: { _ in false }))
    }

    func testFindsGitOnThisMac() {
        XCTAssertNotNil(Git.executable)
    }

    func testAChildThatIgnoresTerminateIsKilled() {
        let started = Date()
        XCTAssertNil(Git.output(of: "/bin/sh", ["-c", "trap '' TERM; sleep 5"], timeout: 0.3))
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
    }

    func testAGrandchildHoldingThePipeDoesNotHoldTheRead() {
        let started = Date()
        _ = Git.output(of: "/bin/sh", ["-c", "sleep 5 & echo hi"], timeout: 0.3)
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
    }

    func testAFastRunStillReturnsItsOutput() {
        XCTAssertEqual(Git.output(of: "/bin/sh", ["-c", "echo hi"], timeout: 2), "hi\n")
        XCTAssertNil(Git.output(of: "/bin/sh", ["-c", "echo hi; exit 3"], timeout: 2))
    }

    func testAFailedCheckKeepsWhatWasKnown() {
        let dirty = RepositoryMonitor.Known(isDirty: true, gitBranch: "main")
        XCTAssertEqual(RepositoryMonitor.merge(dirty, nil), dirty)
        XCTAssertEqual(
            RepositoryMonitor.merge(dirty, GitStatus(branch: "main", isDirty: false)), RepositoryMonitor.Known(isDirty: false, gitBranch: "main"))
        XCTAssertEqual(RepositoryMonitor.merge(RepositoryMonitor.Known(), nil), RepositoryMonitor.Known())
    }

    func testGitIsLookedForAgainAfterAWhile() {
        var now = Date(timeIntervalSince1970: 0)
        var answers: [String?] = [nil, "/usr/bin/git"]
        let lookup = ExecutableLookup(interval: 60, now: { now }) { answers.removeFirst() }
        XCTAssertNil(lookup.path)
        now += 30
        XCTAssertNil(lookup.path, "looked again too soon")
        XCTAssertEqual(answers.count, 1)
        now += 31
        XCTAssertEqual(lookup.path, "/usr/bin/git")
        XCTAssertEqual(lookup.path, "/usr/bin/git")
        XCTAssertEqual(answers.count, 0)
    }

    func testNotARepository() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        XCTAssertNil(Git.read(directory.path))
    }
}

final class GitStatusParserTests: XCTestCase {
    func testHeaderFormsPreserveBranchAndDirtyFlag() {
        for (header, branch) in [
            ("## main...origin/main [ahead 1]", "main"),
            ("## HEAD (no branch)", "detached"),
            ("## No commits yet on feature/日本語", "feature/日本語"),
        ] {
            for dirty in [false, true] {
                var parser = GitStatusParser()
                for byte in (header + "\n" + (dirty ? "?? file\n" : "")).utf8 {
                    parser.append(Data([byte]))
                }
                XCTAssertEqual(parser.status, GitStatus(branch: branch, isDirty: dirty))
            }
        }
    }

    func testEveryChunkBoundaryPreservesBranchAndDirtyStatus() {
        for text in ["## main...origin/main [ahead 1]\n", "## feature/日本語\n M file\n?? new\n"] {
            let bytes = Array(text.utf8)
            for split in 0...bytes.count {
                var parser = GitStatusParser()
                parser.append(Data(bytes[..<split]))
                parser.append(Data(bytes[split...]))
                XCTAssertEqual(parser.status, GitStatus(porcelain: text))
            }
        }
    }

    func testLargeStatusOutputOnlyNeedsOneDirtyFlag() {
        var parser = GitStatusParser()
        parser.append(Data("## main\n".utf8))
        let chunk = Data(String(repeating: " M file\n", count: 1024).utf8)
        for _ in 0..<1024 { parser.append(chunk) }
        XCTAssertEqual(parser.status, GitStatus(branch: "main", isDirty: true))
    }

    func testInvalidAndOversizedHeadersAreRejected() {
        var parser = GitStatusParser()
        parser.append(Data("fatal: no repository\n".utf8))
        XCTAssertNil(parser.status)
        parser = GitStatusParser()
        parser.append(Data(("## " + String(repeating: "x", count: 65536)).utf8))
        parser.append(Data("\n M file\n".utf8))
        XCTAssertNil(parser.status)
    }
}
