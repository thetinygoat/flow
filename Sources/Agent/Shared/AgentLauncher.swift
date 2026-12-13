import Foundation

/// What `flw launch` runs in place of the agent the user typed: the real
/// binary, found on PATH past the shim that called it, with the adapter's
/// changes to its arguments or environment.
struct AgentLauncher: Equatable {
    var executable: String
    /// Including `argv[0]`.
    var arguments: [String]
    var environment: [String: String]

    /// `pid` is the process that becomes the agent. Nil when the agent's
    /// binary is nowhere on PATH but in the shim directory.
    init?(_ adapter: AgentAdapter, arguments: [String], environment: [String: String], flw: String, pid: Int32) {
        var environment = environment
        let shims = environment.removeValue(forKey: AgentEnvironment.shimDirectoryKey)
        guard let executable = Self.resolve(adapter.binary, path: environment["PATH"], excluding: shims) else { return nil }
        self.executable = executable
        var arguments = arguments
        if !AgentEnvironment.agentsDisabled(environment) {
            environment[AgentEnvironment.agentKey] = String(pid)
            switch adapter.launch {
            case let .flags(rewrite):
                arguments = rewrite(arguments, flw)
            case let .environment(variables):
                environment.merge(variables(environment, flw)) { $1 }
            case .none:
                break
            }
        }
        self.arguments = [adapter.binary] + arguments
        self.environment = environment
    }

    /// The first executable file named `binary` in `path`, skipping `excluding`
    /// and the empty entries a shell would read as the current directory.
    static func resolve(_ binary: String, path: String?, excluding: String? = nil) -> String? {
        let excluded = excluding.map(standardized)
        for directory in (path ?? "").split(separator: ":").map(String.init) where standardized(directory) != excluded {
            let candidate = (directory as NSString).appendingPathComponent(binary)
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: candidate, isDirectory: &isDirectory), !isDirectory.boolValue,
                FileManager.default.isExecutableFile(atPath: candidate)
            {
                return candidate
            }
        }
        return nil
    }

    /// A `PATH` entry can reach the shim directory through a symlink, and
    /// running the shim from there would launch it again without end.
    private static func standardized(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }

    /// What `flw launch` tells Flow just before it becomes the agent, which
    /// keeps its pid, so Flow notices when the agent exits without saying
    /// so. Nil outside a Flow terminal or with agents disabled.
    func launchedEvent(agent: String, cwd: String, at: Date) -> AgentEvent? {
        guard !AgentEnvironment.agentsDisabled(environment),
            let surface = environment[AgentEnvironment.surfaceKey].flatMap(UUID.init(uuidString:)),
            let pid = environment[AgentEnvironment.agentKey].flatMap(Int32.init)
        else { return nil }
        return AgentEvent(
            agent: agent, kind: .launched, surfaceID: surface, workspaceID: environment[AgentEnvironment.workspaceKey].flatMap(UUID.init(uuidString:)),
            cwd: cwd, at: at, pid: pid)
    }

    func exec() -> Never {
        let argv = arguments.map { strdup($0) } + [nil]
        let envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        execve(executable, argv, envp)
        FileHandle.standardError.write(Data("flw: \(executable): \(String(cString: strerror(errno)))\n".utf8))
        exit(126)
    }
}

/// The per-terminal directory of scripts that stand in for agent binaries,
/// so typing an agent's name runs it through `flw launch`.
enum AgentShims {
    /// Each running Flow keeps its terminals' shims apart, so two copies of
    /// the app never remove each other's.
    static func root(pid: pid_t = getpid(), temporaryDirectory: String = NSTemporaryDirectory()) -> String {
        (temporaryDirectory as NSString).appendingPathComponent("flow-shims/\(pid)")
    }

    /// Where the shell integration installs a terminal's shims.
    static func directory(for surface: UUID, root: String = root()) -> String {
        (root as NSString).appendingPathComponent(surface.uuidString)
    }

    static func remove(surface: UUID, root: String = root()) {
        try? FileManager.default.removeItem(atPath: directory(for: surface, root: root))
    }

    /// Every terminal's shims, when this Flow quits.
    static func removeAll(root: String = root()) {
        try? FileManager.default.removeItem(atPath: root)
    }

    static func script(for adapter: AgentAdapter, directory: String, flw: String) -> String {
        """
        #!/bin/sh
        \(AgentEnvironment.shimDirectoryKey)=\(directory.shellQuoted) exec \(flw.shellQuoted) launch \(adapter.name) "$@"

        """
    }

    /// Writes a shim for each adapter whose binary is on `path`, and removes
    /// shims for binaries that have gone. Other files in `directory` are left alone.
    static func install(in directory: String, path: String?, flw: String, adapters: [AgentAdapter] = AgentAdapter.all) throws {
        let files = FileManager.default
        try files.createDirectory(atPath: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for adapter in adapters {
            let shim = (directory as NSString).appendingPathComponent(adapter.binary)
            guard AgentLauncher.resolve(adapter.binary, path: path, excluding: directory) != nil else {
                if files.fileExists(atPath: shim) { try files.removeItem(atPath: shim) }
                continue
            }
            let contents = Data(script(for: adapter, directory: directory, flw: flw).utf8)
            if files.contents(atPath: shim) != contents {
                try contents.write(to: URL(fileURLWithPath: shim), options: .atomic)
            }
            try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: shim)
        }
    }

    /// Removes the shims of Flows that have quit, and of this Flow's
    /// terminals that no longer exist.
    static func removeStale(temporaryDirectory: String = NSTemporaryDirectory(), pid: pid_t = getpid(), isLive: (UUID) -> Bool) {
        let files = FileManager.default
        let roots = (temporaryDirectory as NSString).appendingPathComponent("flow-shims")
        for name in (try? files.contentsOfDirectory(atPath: roots)) ?? [] {
            guard let owner = pid_t(name), owner > 0, owner != pid else { continue }
            if !AgentEnvironment.isRunning(owner) {
                try? files.removeItem(atPath: (roots as NSString).appendingPathComponent(name))
            }
        }
        let own = root(pid: pid, temporaryDirectory: temporaryDirectory)
        for name in (try? files.contentsOfDirectory(atPath: own)) ?? [] where !(UUID(uuidString: name).map(isLive) ?? false) {
            try? files.removeItem(atPath: (own as NSString).appendingPathComponent(name))
        }
    }
}
