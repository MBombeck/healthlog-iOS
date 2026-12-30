import Foundation

/// Where a test leaves pictures and logs for someone to look at: a folder of
/// its own for every run.
///
/// `/tmp` inside the simulator is the Mac's own `/tmp`. A test that writes to
/// a fixed folder there shares it with every other run on the Mac: one run
/// clears the folder the other is about to read, or a picture from yesterday
/// keeps a check green that no longer draws anything. So nothing in the test
/// targets names a folder under `/tmp` or a fixed one in the temporary
/// directory; it asks here (the lint rule `shared_test_folder` holds that).
///
/// The folder is `/tmp/hl-test-out/<run>/<name>`. `<run>` is what the gate
/// passes in `HL_TEST_RUN`, new for every call; without the gate it is the
/// simulator, and two runs on one simulator cannot overlap. A caller that
/// wants the files somewhere else names the folder in the test's own
/// variable, which is taken as it is.
///
/// This is for output. Files a test only needs itself go to the temporary
/// directory under a name with a `UUID`.
enum TestOutput {
    static func directory(
        _ name: String,
        override variable: String? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        if let variable, let path = environment[variable], !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return root
            .appendingPathComponent(run(in: environment), isDirectory: true)
            .appendingPathComponent(name, isDirectory: true)
    }

    /// The name of this run. A process of its own at the very least.
    static func run(in environment: [String: String]) -> String {
        for variable in ["HL_TEST_RUN", "SIMULATOR_UDID"] {
            if let value = environment[variable], !value.isEmpty { return value }
        }
        return "process-\(ProcessInfo.processInfo.processIdentifier)"
    }

    /// The Mac's `/tmp` in the simulator; a phone has no way there.
    private static var root: URL {
        #if targetEnvironment(simulator) || os(macOS)
            URL(fileURLWithPath: "/tmp/hl-test-out", isDirectory: true)
        #else
            FileManager.default.temporaryDirectory.appendingPathComponent("hl-test-out", isDirectory: true)
        #endif
    }
}
