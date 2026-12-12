import Foundation

/// The repositories behind the terminals' directories, for every window at
/// once. Directories are looked up off the main thread and the answers kept,
/// so the windows ask without waiting: an unknown directory answers with its
/// folder name and no status until its lookup comes back. Lookups and checks
/// don't wait for each other, so one on a stalled disk holds up no other. The
/// branch is read from HEAD when watching starts and whenever HEAD changes;
/// the dirty state comes from `git status`, run when FSEvents reports a
/// relevant change and never more often than the repository's last run
/// allows. Windows on one repository share its watcher and its `git status`
/// runs.
@MainActor
final class RepositoryMonitor {
    /// One window's part: the directories it shows, and what it does when
    /// an answer about them changes.
    @MainActor
    final class Client {
        var onUpdate: (() -> Void)?
        fileprivate private(set) var directories: Set<String> = []
        private let monitor: RepositoryMonitor

        fileprivate init(monitor: RepositoryMonitor) {
            self.monitor = monitor
        }

        /// Watches the repositories behind `directories`, in place of the
        /// ones given before. Empty when the window goes.
        func watch(_ directories: [String]) {
            self.directories = Set(directories)
            monitor.update()
        }

        func name(for directory: String) -> String {
            monitor.name(for: directory)
        }

        func status(for directory: String) -> GitStatus? {
            monitor.status(for: directory)
        }

        /// A terminal changed directory, which can follow a `git init` or a
        /// deleted repository, so every directory is looked up again: those in
        /// use now, the rest when next asked for. The answers known so far
        /// stand until the new ones come back.
        func directoriesMayHaveChanged() {
            monitor.lookUpAgain()
        }
    }

    @MainActor
    private final class Watched {
        let repository: GitRepository
        var branch: String?
        var gitBranch: String?
        var isDirty: Bool?
        var events: FileEvents?
        var isChecking = false
        var needsCheck = false
        var isScheduled = false
        var nextCheck = Date.distantPast
        var branchReads = 0

        init(repository: GitRepository, branch: String?) {
            self.repository = repository
            self.branch = branch
        }
    }

    private struct Answer {
        var repository: GitRepository?
        var branch: String?
        var generation: Int
    }

    private let resolve: @Sendable (String) -> GitRepository?
    private let home: String?
    private let clients = NSHashTable<Client>.weakObjects()
    /// By directory; nil for one outside any repository.
    private var answers: [String: Answer] = [:]
    /// The generation each lookup still out started in.
    private var pending: [String: Int] = [:]
    /// Asked again while a lookup was still out.
    private var askedAgain: Set<String> = []
    /// Moves on when a terminal changes directory; answers from before then
    /// are looked up again.
    private var generation = 0
    private var watched: [GitRepository: Watched] = [:]
    private let lookups = DispatchQueue(label: "dev.thetinygoat.flow.git-lookup", qos: .userInitiated, attributes: .concurrent)
    private let checks = DispatchQueue(label: "dev.thetinygoat.flow.git", qos: .utility, attributes: .concurrent)
    private(set) var finishedChecks = 0
    private(set) var finishedLookups = 0

    init(resolve: @escaping @Sendable (String) -> GitRepository? = { GitRepository(containing: $0) }, home: String? = GitRepository.home) {
        self.resolve = resolve
        self.home = home
    }

    func client() -> Client {
        let client = Client(monitor: self)
        clients.add(client)
        return client
    }

    /// Inside a repository a directory is named after it, so a workspace
    /// keeps its name in a subdirectory. A repository at home holds dotfiles
    /// rather than a project, so it names nothing.
    func name(for directory: String) -> String {
        lookUpIfStale(directory)
        guard let repository = repository(for: directory), repository.workTree != home else { return directory.folderName }
        return (repository.workTree as NSString).lastPathComponent
    }

    func status(for directory: String) -> GitStatus? {
        lookUpIfStale(directory)
        guard let repository = repository(for: directory), let state = watched[repository],
            let branch = state.branch ?? state.gitBranch
        else { return nil }
        return GitStatus(branch: branch, isDirty: state.isDirty ?? false)
    }

    /// The directory's own answer, or else that of the innermost repository
    /// already known to hold it, until its own comes back. A directory holds
    /// it when it is under the working tree, or under a directory already
    /// found in that repository, which may be spelled through a symlink.
    private func repository(for directory: String) -> GitRepository? {
        if let answer = answers[directory] { return answer.repository }
        func holds(_ path: String) -> Bool { directory == path || directory.hasPrefix(path + "/") }
        return answers.lazy.compactMap { key, answer in answer.repository.flatMap { holds(key) || holds($0.workTree) ? $0 : nil } }
            .max { $0.workTree.count < $1.workTree.count }
    }

    private var directoriesInUse: Set<String> {
        clients.allObjects.reduce(into: []) { $0.formUnion($1.directories) }
    }

    /// A directory still being looked up may be a repository of its own, so
    /// it shares the watcher of one holding it but starts none.
    private func update() {
        let inUse = directoriesInUse
        inUse.forEach(lookUpIfStale)
        var repositories = Set<GitRepository>()
        for directory in inUse {
            if let answer = answers[directory] {
                answer.repository.map { _ = repositories.insert($0) }
            } else if let holding = repository(for: directory), watched[holding] != nil {
                repositories.insert(holding)
            }
        }
        for repository in repositories where watched[repository] == nil {
            startWatching(repository)
        }
        for repository in watched.keys where !repositories.contains(repository) {
            watched.removeValue(forKey: repository)
        }
    }

    private func lookUpIfStale(_ directory: String) {
        if let started = pending[directory] {
            if started < generation { askedAgain.insert(directory) }
            return
        }
        guard answers[directory]?.generation != generation else { return }
        lookUp(directory)
    }

    private func lookUpAgain() {
        generation += 1
        directoriesInUse.forEach(lookUpIfStale)
    }

    private func lookUp(_ directory: String) {
        pending[directory] = generation
        let resolve = resolve, generation = generation
        lookups.async { [weak self] in
            let repository = resolve(directory)
            let answer = Answer(repository: repository, branch: repository?.branch, generation: generation)
            Task { @MainActor in self?.found(answer, for: directory) }
        }
    }

    private func found(_ answer: Answer, for directory: String) {
        pending.removeValue(forKey: directory)
        finishedLookups += 1
        var changed = repository(for: directory) != answer.repository
        answers[directory] = answer
        if let repository = answer.repository, let state = watched[repository], state.branch != answer.branch {
            state.branch = answer.branch
            changed = true
        }
        if askedAgain.remove(directory) != nil {
            lookUp(directory)
        }
        guard changed else { return }
        update()
        notify()
    }

    private func notify() {
        clients.allObjects.forEach { $0.onUpdate?() }
    }

    private func startWatching(_ repository: GitRepository) {
        let branch = answers.values.first { $0.repository == repository }?.branch
        let state = Watched(repository: repository, branch: branch)
        // Paths are filtered where they arrive, off the main thread; a build
        // can report thousands at a time.
        state.events = FileEvents(paths: repository.watchedPaths()) { [weak self, weak state] paths in
            guard paths.contains(where: repository.isRelevant) else { return }
            let headChanged = paths.contains(repository.gitDir + "/HEAD")
            DispatchQueue.main.async {
                guard let self, let state, self.isCurrent(state) else { return }
                if headChanged { self.readBranch(state) }
                self.requestCheck(state)
            }
        }
        watched[repository] = state
        // The known branch may be from before the repository was last
        // watched, and HEAD may have moved since.
        readBranch(state)
        requestCheck(state)
    }

    private func isCurrent(_ state: Watched) -> Bool {
        watched[state.repository] === state
    }

    /// Read off the stream's queue, which stopping a watcher waits for on
    /// the main thread. Only the latest read counts.
    private func readBranch(_ state: Watched) {
        state.branchReads += 1
        let read = state.branchReads, repository = state.repository
        lookups.async { [weak self] in
            let branch = repository.branch
            Task { @MainActor in
                guard let self, self.isCurrent(state), state.branchReads == read, state.branch != branch else { return }
                state.branch = branch
                self.notify()
            }
        }
    }

    private func requestCheck(_ state: Watched) {
        guard !state.isChecking else {
            state.needsCheck = true
            return
        }
        guard !state.isScheduled else { return }
        state.isScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, state.nextCheck.timeIntervalSinceNow)) { [weak self, weak state] in
            guard let self, let state, self.isCurrent(state) else { return }
            state.isScheduled = false
            self.check(state)
        }
    }

    private func check(_ state: Watched) {
        state.isChecking = true
        let workTree = state.repository.workTree
        checks.async {
            let started = Date()
            let status = Git.read(workTree)
            let duration = Date().timeIntervalSince(started)
            Task { @MainActor in
                state.isChecking = false
                self.finishedChecks += 1
                guard self.isCurrent(state) else { return }
                state.nextCheck = Date() + Self.delay(after: duration)
                let known = Self.merge(Known(isDirty: state.isDirty, gitBranch: state.gitBranch), status)
                let changed = known != Known(isDirty: state.isDirty, gitBranch: state.gitBranch)
                state.isDirty = known.isDirty
                state.gitBranch = known.gitBranch
                if changed { self.notify() }
                if state.needsCheck {
                    state.needsCheck = false
                    self.requestCheck(state)
                }
            }
        }
    }

    struct Known: Equatable {
        var isDirty: Bool?
        var gitBranch: String?
    }

    /// A check that failed, timed out or could not run says nothing about the
    /// tree, so it keeps what was known instead of showing a dirty tree as clean.
    nonisolated static func merge(_ known: Known, _ result: GitStatus?) -> Known {
        guard let result else { return known }
        return Known(isDirty: result.isDirty, gitBranch: result.branch)
    }

    /// How long to wait before the next check. A typical repository answers
    /// in milliseconds and is checked at most once a second while files
    /// change; one that takes longer waits ten times as long as it took.
    nonisolated static func delay(after duration: TimeInterval) -> TimeInterval {
        min(max(1, duration * 10), 60)
    }
}
