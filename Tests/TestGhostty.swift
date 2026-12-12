import GhosttyKit

enum TestGhostty {
    static let initialized: Bool = ghostty_init(UInt(CommandLine.argc), CommandLine.unsafeArgv) == GHOSTTY_SUCCESS
}
