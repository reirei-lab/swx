#if canImport(Darwin)
import Darwin
import Foundation
import Testing

struct CLIProcessTests {
    private static let fixtureManifest = #"""
        // swift-tools-version: 6.0
        import PackageDescription

        let package = Package(
            name: "Fixture",
            targets: [.executableTarget(name: "fixture")]
        )
        """#

    private static let fixtureMainC = #"""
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
            if (argc != 4 || strcmp(argv[1], "--flag") || strcmp(argv[2], "two words") ||
                strcmp(argv[3], "") || !marker || strcmp(marker, "present") ||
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
            for (;;) pause();
        }
        """#

    @Test func interruptReachesFinalExecutableWithoutOrphaningIt() throws {
        let fileManager = FileManager.default
        let tempRoot = fileManager.temporaryDirectory
            .appendingPathComponent("swx-process-test-\(UUID().uuidString)", isDirectory: true)
        let repoDirectory = tempRoot.appendingPathComponent("repo", isDirectory: true)
        let callerDirectory = tempRoot.appendingPathComponent("caller", isDirectory: true)
        let isolatedHome = tempRoot.appendingPathComponent("home", isDirectory: true)
        defer { try? fileManager.removeItem(at: tempRoot) }

        try fileManager.createDirectory(
            at: repoDirectory.appendingPathComponent("Sources/fixture", isDirectory: true),
            withIntermediateDirectories: true
        )
        try fileManager.createDirectory(at: callerDirectory, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: isolatedHome, withIntermediateDirectories: true)
        try Self.fixtureManifest.write(
            to: repoDirectory.appendingPathComponent("Package.swift"),
            atomically: true,
            encoding: .utf8
        )
        try Self.fixtureMainC.write(
            to: repoDirectory.appendingPathComponent("Sources/fixture/main.c"),
            atomically: true,
            encoding: .utf8
        )
        try Data().write(to: callerDirectory.appendingPathComponent("caller-marker"))

        try runGit(
            ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
             "init"], in: repoDirectory)
        try runGit(
            ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
             "add", "."], in: repoDirectory)
        try runGit(
            ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
             "commit", "-m", "fixture"], in: repoDirectory)

        let bundleURL = Bundle(for: BundleLocator.self).bundleURL
        let swxURL = bundleURL.deletingLastPathComponent().appendingPathComponent("swx")
        try #require(fileManager.fileExists(atPath: swxURL.path), "Built swx must sit next to the test bundle")

        let stdinURL = tempRoot.appendingPathComponent("stdin.txt")
        let stdoutURL = tempRoot.appendingPathComponent("stdout.txt")
        let stderrURL = tempRoot.appendingPathComponent("stderr.txt")
        try Data("x".utf8).write(to: stdinURL)
        try Data().write(to: stdoutURL)
        try Data().write(to: stderrURL)
        let stdinHandle = try FileHandle(forReadingFrom: stdinURL)
        defer { try? stdinHandle.close() }
        let stdoutHandle = try FileHandle(forWritingTo: stdoutURL)
        defer { try? stdoutHandle.close() }
        let stderrHandle = try FileHandle(forWritingTo: stderrURL)
        defer { try? stderrHandle.close() }

        let process = Process()
        process.executableURL = swxURL
        process.arguments = ["fixture/local", "--", "--flag", "two words", ""]
        process.currentDirectoryURL = callerDirectory
        process.standardInput = stdinHandle
        process.standardOutput = stdoutHandle
        process.standardError = stderrHandle
        var environment = ProcessInfo.processInfo.environment
        environment["HOME"] = isolatedHome.path
        environment["CFFIXED_USER_HOME"] = isolatedHome.path
        environment["GIT_CONFIG_NOSYSTEM"] = "1"
        environment["GIT_CONFIG_GLOBAL"] = "/dev/null"
        environment["GIT_ALLOW_PROTOCOL"] = "file"
        environment["GIT_CONFIG_COUNT"] = "1"
        environment["GIT_CONFIG_KEY_0"] = "url.\(repoDirectory.absoluteURL.absoluteString).insteadOf"
        environment["GIT_CONFIG_VALUE_0"] = "https://github.com/fixture/local.git"
        environment["SWX_FIXTURE_MARKER"] = "present"
        process.environment = environment

        try process.run()
        let launcherPID = process.processIdentifier

        var fixturePID: pid_t?
        defer {
            if let fixturePID, fixturePID != launcherPID, kill(fixturePID, 0) == 0 {
                _ = kill(fixturePID, SIGKILL)
            }
            if process.isRunning {
                _ = kill(launcherPID, SIGKILL)
            }
            process.waitUntilExit()
        }

        // Wait at most 60 seconds for the fixture to print its PID (or for swx to exit).
        let clock = ContinuousClock()
        let readinessDeadline = clock.now + .seconds(60)
        while clock.now < readinessDeadline {
            if let output = try? String(contentsOf: stdoutURL, encoding: .utf8),
               let newline = output.firstIndex(of: "\n"),
               let pid = pid_t(output[..<newline]), pid > 0 {
                fixturePID = pid
                break
            }
            if process.isRunning == false { break }
            usleep(50_000)
        }
        let executablePID = try #require(
            fixturePID,
            "fixture did not report its PID; stderr: \((try? String(contentsOf: stderrURL, encoding: .utf8)) ?? "")"
        )

        try #require(getpgid(launcherPID) == launcherPID, "Send only to the isolated launcher group")
        #expect(getpgid(executablePID) == launcherPID)
        try #require(kill(-launcherPID, SIGINT) == 0)

        let exitDeadline = clock.now + .seconds(5)
        while process.isRunning, clock.now < exitDeadline {
            usleep(50_000)
        }
        try #require(process.isRunning == false, "swx did not exit after SIGINT")
        process.waitUntilExit()
        #expect(process.terminationReason == .exit)
        #expect(process.terminationStatus == 42)
        let stderrOutput = (try? String(contentsOf: stderrURL, encoding: .utf8)) ?? ""
        #expect(stderrOutput.contains("fixture received SIGINT"))
        errno = 0
        #expect(kill(executablePID, 0) == -1 && errno == ESRCH, "The fixture must not outlive swx")
    }

    private class BundleLocator {}

    private func runGit(_ arguments: [String], in directory: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = arguments
        process.currentDirectoryURL = directory
        process.environment = [
            "GIT_CONFIG_NOSYSTEM": "1",
            "GIT_CONFIG_GLOBAL": "/dev/null",
            "GIT_ALLOW_PROTOCOL": "file",
            "PATH": "/usr/bin:/bin",
            "HOME": directory.path,
        ]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        process.waitUntilExit()
        let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        try #require(process.terminationStatus == 0, "git \(arguments) failed: \(output)")
    }
}
#endif
