#if canImport(Darwin)
import Darwin
import Foundation
import Testing

struct CLIIntegrationFixture {
    static let fixtureManifest = #"""
        // swift-tools-version: 6.0
        import PackageDescription

        let package = Package(
            name: "Fixture",
            targets: [.executableTarget(name: "fixture")]
        )
        """#

    static let fixtureMainC = #"""
        #include <signal.h>
        #include <stdio.h>
        #include <stdlib.h>
        #include <string.h>
        #include <unistd.h>

        static void interrupted(int signal) {
            (void)signal;
            static const char message[] = "fixture received SIGINT\n";
            (void)write(STDERR_FILENO, message, sizeof(message) - 1);
            _exit(42);
        }

        int main(int argc, char **argv) {
            const char *marker = getenv("SWX_FIXTURE_MARKER");
            const char *expected_argv0 = getenv("SWX_FIXTURE_EXPECTED_ARGV0");
            const char *exit_status = getenv("SWX_FIXTURE_EXIT_STATUS");
            if (argc != 4 || strcmp(argv[1], "--flag") || strcmp(argv[2], "two words") ||
                strcmp(argv[3], "") || !expected_argv0 || strcmp(argv[0], expected_argv0) ||
                !marker || strcmp(marker, "present") ||
                access("caller-marker", F_OK) != 0 || getchar() != 'x') {
                fputs("fixture invocation mismatch\n", stderr);
                return 2;
            }
            struct sigaction action = {0};
            action.sa_handler = interrupted;
            sigemptyset(&action.sa_mask);
            if (sigaction(SIGINT, &action, NULL) != 0) return 3;
            alarm(15);
            printf("%d\n", getpid());
            fflush(stdout);
            if (exit_status) return atoi(exit_status);
            for (;;) pause();
        }
        """#

    let tempRootURL: URL
    let repoURL: URL
    let callerURL: URL
    let homeURL: URL
    let fixtureExitStatus: String?

    var cacheURL: URL {
        homeURL.appendingPathComponent(".swx/cache/fixture/local/HEAD", isDirectory: true)
    }

    var productURL: URL {
        cacheURL.appendingPathComponent(".build/release/fixture")
    }

    static func create(exitStatus: String? = nil) throws -> CLIIntegrationFixture {
        let fileManager = FileManager.default
        let tempRootURL = fileManager.temporaryDirectory
            .appendingPathComponent("swx-process-test-\(UUID().uuidString)", isDirectory: true)
        let fixture = CLIIntegrationFixture(
            tempRootURL: tempRootURL,
            repoURL: tempRootURL.appendingPathComponent("repo", isDirectory: true),
            callerURL: tempRootURL.appendingPathComponent("caller", isDirectory: true),
            homeURL: tempRootURL.appendingPathComponent("home", isDirectory: true),
            fixtureExitStatus: exitStatus
        )

        do {
            try fileManager.createDirectory(
                at: fixture.repoURL.appendingPathComponent("Sources/fixture", isDirectory: true),
                withIntermediateDirectories: true
            )
            try fileManager.createDirectory(at: fixture.callerURL, withIntermediateDirectories: true)
            try fileManager.createDirectory(at: fixture.homeURL, withIntermediateDirectories: true)
            try Self.fixtureManifest.write(
                to: fixture.repoURL.appendingPathComponent("Package.swift"),
                atomically: true,
                encoding: .utf8
            )
            try Self.fixtureMainC.write(
                to: fixture.repoURL.appendingPathComponent("Sources/fixture/main.c"),
                atomically: true,
                encoding: .utf8
            )
            try Data().write(to: fixture.callerURL.appendingPathComponent("caller-marker"))

            try fixture.runGit(
                ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "init"],
                in: fixture.repoURL
            )
            try fixture.runGit(
                ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "add", "."],
                in: fixture.repoURL
            )
            try fixture.runGit(
                ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-m", "fixture"],
                in: fixture.repoURL
            )

            try fileManager.createDirectory(
                at: fixture.cacheURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try fixture.runGit(["clone", fixture.repoURL.path, fixture.cacheURL.path], in: nil)
            try fixture.prewarmSwiftManifest()
            return fixture
        } catch {
            try? fileManager.removeItem(at: tempRootURL)
            throw error
        }
    }

    func prewarmSwiftManifest() throws {
        let result = try runProcess(
            executable: "/usr/bin/swift",
            arguments: ["package", "--disable-sandbox", "describe", "--type", "json"],
            currentDirectory: cacheURL,
            environment: launchEnvironment()
        )
        try #require(result.status == 0, "swift package describe failed: \(result.output)")
    }

    func removePreparedCache() throws {
        try FileManager.default.removeItem(at: cacheURL)
    }

    func buildProduct() throws {
        let result = try runProcess(
            executable: "/usr/bin/swift",
            arguments: ["build", "-c", "release"],
            currentDirectory: cacheURL,
            environment: launchEnvironment()
        )
        try #require(result.status == 0, "swift build failed: \(result.output)")
    }

    func launch(signingIdentity: String? = nil, signingIdentifier: String? = nil) throws -> LaunchedCLI {
        let fileManager = FileManager.default
        let launchID = UUID().uuidString
        let stdinURL = tempRootURL.appendingPathComponent("stdin-\(launchID).txt")
        let stdoutURL = tempRootURL.appendingPathComponent("stdout-\(launchID).txt")
        let stderrURL = tempRootURL.appendingPathComponent("stderr-\(launchID).txt")
        try Data("x".utf8).write(to: stdinURL)
        try Data().write(to: stdoutURL)
        try Data().write(to: stderrURL)

        let stdinHandle = try FileHandle(forReadingFrom: stdinURL)
        let stdoutHandle = try FileHandle(forWritingTo: stdoutURL)
        let stderrHandle = try FileHandle(forWritingTo: stderrURL)

        var arguments = ["fixture/local"]
        if let signingIdentity, let signingIdentifier {
            arguments.append("--sign-identity=\(signingIdentity)")
            arguments.append("--sign-identifier=\(signingIdentifier)")
        }
        arguments.append("--")
        arguments.append(contentsOf: ["--flag", "two words", ""])

        let bundleURL = Bundle(for: BundleLocator.self).bundleURL
        let swxURL = bundleURL.deletingLastPathComponent().appendingPathComponent("swx")
        try #require(fileManager.fileExists(atPath: swxURL.path), "Built swx must sit next to the test bundle")

        let process = Process()
        process.executableURL = swxURL
        process.arguments = arguments
        process.currentDirectoryURL = callerURL
        process.standardInput = stdinHandle
        process.standardOutput = stdoutHandle
        process.standardError = stderrHandle
        process.environment = launchEnvironment()

        do {
            try process.run()
        } catch {
            try? stdinHandle.close()
            try? stdoutHandle.close()
            try? stderrHandle.close()
            throw error
        }
        try? stdinHandle.close()
        try? stdoutHandle.close()
        try? stderrHandle.close()

        return LaunchedCLI(process: process, stdinURL: stdinURL, stdoutURL: stdoutURL, stderrURL: stderrURL)
    }

    func isolatedEnvironment() -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        environment["HOME"] = homeURL.path
        environment["CFFIXED_USER_HOME"] = homeURL.path
        environment["GIT_CONFIG_NOSYSTEM"] = "1"
        environment["GIT_CONFIG_GLOBAL"] = "/dev/null"
        environment["GIT_ALLOW_PROTOCOL"] = "file"
        environment["_"] = "/usr/bin/swift"
        return environment
    }

    func launchEnvironment() -> [String: String] {
        var environment = isolatedEnvironment()
        environment["GIT_CONFIG_COUNT"] = "1"
        environment["GIT_CONFIG_KEY_0"] = "url.\(repoURL.absoluteURL.absoluteString).insteadOf"
        environment["GIT_CONFIG_VALUE_0"] = "https://github.com/fixture/local.git"
        environment["SWX_FIXTURE_MARKER"] = "present"
        environment["SWX_FIXTURE_EXPECTED_ARGV0"] = productURL.path
        if let fixtureExitStatus {
            environment["SWX_FIXTURE_EXIT_STATUS"] = fixtureExitStatus
        }
        return environment
    }

    private func runGit(_ arguments: [String], in directory: URL?) throws {
        let result = try runProcess(
            executable: "/usr/bin/git",
            arguments: arguments,
            currentDirectory: directory,
            environment: isolatedEnvironment()
        )
        try #require(result.status == 0, "git \(arguments) failed: \(result.output)")
    }
}

struct LaunchedCLI {
    let process: Process
    let stdinURL: URL
    let stdoutURL: URL
    let stderrURL: URL

    func stdoutContents() -> String {
        (try? String(contentsOf: stdoutURL, encoding: .utf8)) ?? ""
    }

    func stderrContents() -> String {
        (try? String(contentsOf: stderrURL, encoding: .utf8)) ?? ""
    }
}

func waitForFixturePID(_ launch: LaunchedCLI) throws -> pid_t {
    var fixturePID: pid_t?

    // Wait at most 60 seconds for the fixture to print its PID (or for swx to exit).
    let clock = ContinuousClock()
    let readinessDeadline = clock.now + .seconds(60)
    while clock.now < readinessDeadline {
        let output = launch.stdoutContents()
        if let newline = output.firstIndex(of: "\n"),
           let pid = pid_t(output[..<newline]), pid > 0 {
            fixturePID = pid
            break
        }
        if processIsRunning(launch.process) == false { break }
        usleep(50_000)
    }
    return try #require(
        fixturePID,
        "fixture did not report its PID; stderr: \(launch.stderrContents())"
    )
}

func interruptProcessGroupAndExpectFixtureExit(_ launch: LaunchedCLI, fixturePID: pid_t) throws {
    let launcherPID = launch.process.processIdentifier
    try #require(getpgid(launcherPID) == launcherPID, "Send only to the isolated launcher group")
    #expect(getpgid(fixturePID) == launcherPID)
    try #require(kill(-launcherPID, SIGINT) == 0)
    try waitForProcessExit(launch.process, timeout: 5)
    #expect(launch.process.terminationReason == .exit)
    #expect(launch.process.terminationStatus == 42)
    #expect(launch.stderrContents().contains("fixture received SIGINT"))
    errno = 0
    #expect(kill(fixturePID, 0) == -1 && errno == ESRCH, "The fixture must not outlive swx")
}

func waitForProcessExit(_ process: Process, timeout: TimeInterval) throws {
    let clock = ContinuousClock()
    let deadline = clock.now + .seconds(timeout)
    while processIsRunning(process), clock.now < deadline {
        usleep(50_000)
    }
    try #require(processIsRunning(process) == false, "process did not exit")
    process.waitUntilExit()
}

func terminate(_ launch: LaunchedCLI, fixturePID: pid_t? = nil) {
    if let fixturePID, fixturePID != launch.process.processIdentifier, kill(fixturePID, 0) == 0 {
        _ = kill(fixturePID, SIGKILL)
    }
    if processIsRunning(launch.process) {
        _ = kill(launch.process.processIdentifier, SIGKILL)
    }
    launch.process.waitUntilExit()
}

func processIsRunning(_ process: Process) -> Bool {
    process.isRunning
}

func runProcess(
    executable: String,
    arguments: [String],
    currentDirectory: URL?,
    environment: [String: String]
) throws -> (status: Int32, output: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    process.currentDirectoryURL = currentDirectory
    process.environment = environment
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    try process.run()
    process.waitUntilExit()
    let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    return (process.terminationStatus, output)
}

func runCodesignDisplay(at path: String) throws -> (status: Int32, output: String) {
    let result = try runProcess(
        executable: "/usr/bin/codesign",
        arguments: ["-dv", path],
        currentDirectory: nil,
        environment: ProcessInfo.processInfo.environment
    )
    return result
}

private class BundleLocator {}
#endif
