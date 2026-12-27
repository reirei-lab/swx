#if canImport(Darwin)
import Darwin
import Foundation
import Testing
@testable import Core

struct RunnerSigningTests {
    @Test func signedOutputFileNameUsesNulSeparatedSHA256() {
        let fileName = signedOutputFileName(
            productName: "fixture",
            identity: "-",
            identifier: "com.example.fixture"
        )

        #expect(fileName == ".swx-signed-ddca2f7ff49f9384267500763e4d4e5af2dccdac13e7bdc42e5af92d169271bb")
        #expect(fileName != signedOutputFileName(
            productName: "fixture",
            identity: "-",
            identifier: "com.example.other"
        ))
    }

    @Test func signExecutableCreatesSignedCopyWithoutChangingOriginal() throws {
        let fileManager = FileManager.default
        let fixture = try makeExecutableFixture()
        defer { try? fileManager.removeItem(at: fixture.rootURL) }

        let originalData = try Data(contentsOf: fixture.sourceURL)
        let originalAttributes = try fileManager.attributesOfItem(atPath: fixture.sourceURL.path)
        let originalInode = try #require(originalAttributes[.systemFileNumber] as? NSNumber)

        let signedPath = try runnerSign(fixture.runner, identity: "-", identifier: "com.example.fixture")
        let signedURL = URL(fileURLWithPath: signedPath)

        #expect(signedURL.deletingLastPathComponent() == fixture.sourceURL.deletingLastPathComponent())
        #expect(signedURL.lastPathComponent == signedOutputFileName(
            productName: "fixture",
            identity: "-",
            identifier: "com.example.fixture"
        ))
        #expect(access(signedPath, X_OK) == 0)
        #expect(try Data(contentsOf: fixture.sourceURL) == originalData)
        let unchangedAttributes = try fileManager.attributesOfItem(atPath: fixture.sourceURL.path)
        #expect(unchangedAttributes[.systemFileNumber] as? NSNumber == originalInode)

        let display = try runCodesignDisplay(at: signedPath)
        #expect(display.status == 0)
        #expect(display.stderr.contains("Identifier=com.example.fixture"))
        #expect(display.stderr.contains("Signature=adhoc"))

        let siblings = try fileManager.contentsOfDirectory(atPath: fixture.sourceURL.deletingLastPathComponent().path)
        #expect(siblings.contains { $0.contains(".swx-signing-") } == false)
    }


    @Test func signExecutableResolvesSourceSymlinkBeforeChoosingOutputDirectory() throws {
        let fileManager = FileManager.default
        let rootURL = fileManager.temporaryDirectory
            .appendingPathComponent("swx-signing-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: rootURL) }
        let releaseURL = rootURL.appendingPathComponent(".build/release", isDirectory: true)
        let realDirectoryURL = rootURL.appendingPathComponent("actual", isDirectory: true)
        let realExecutableURL = realDirectoryURL.appendingPathComponent("real-fixture")
        let symlinkURL = releaseURL.appendingPathComponent("fixture")
        try fileManager.createDirectory(at: releaseURL, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: realDirectoryURL, withIntermediateDirectories: true)
        try fileManager.copyItem(at: URL(fileURLWithPath: "/bin/echo"), to: realExecutableURL)
        try fileManager.createSymbolicLink(atPath: symlinkURL.path, withDestinationPath: realExecutableURL.path)

        let runner = Runner(packagePath: rootURL.path)
        let signedPath = try runnerSign(runner, identity: "-", identifier: "com.example.fixture")
        let signedURL = URL(fileURLWithPath: signedPath)

        #expect(signedURL.deletingLastPathComponent() == realDirectoryURL)
        #expect(try fileManager.destinationOfSymbolicLink(atPath: symlinkURL.path) == realExecutableURL.path)
    }

    @Test func signingFailureDoesNotCreateSignedOutputOrLeaveTemporaryCopy() throws {
        let fileManager = FileManager.default
        let fixture = try makeExecutableFixture()
        defer { try? fileManager.removeItem(at: fixture.rootURL) }
        let missingIdentity = "swx-missing-identity-\(UUID().uuidString)"

        do {
            _ = try runnerSign(fixture.runner, identity: missingIdentity, identifier: "com.example.fixture")
            Issue.record("Signing with a missing identity should fail")
        } catch SigningError.codesignFailed {
        } catch {
            Issue.record("Unexpected signing error: \(error)")
        }

        let outputName = signedOutputFileName(
            productName: "fixture",
            identity: missingIdentity,
            identifier: "com.example.fixture"
        )
        let outputPath = fixture.sourceURL.deletingLastPathComponent()
            .appendingPathComponent(outputName).path
        #expect(fileManager.fileExists(atPath: outputPath) == false)
        let siblings = try fileManager.contentsOfDirectory(atPath: fixture.sourceURL.deletingLastPathComponent().path)
        #expect(siblings.contains { $0.contains(".swx-signing-") } == false)
    }

    @Test func signingFailureDoesNotFallBackToExistingSignedOutput() throws {
        let fileManager = FileManager.default
        let fixture = try makeExecutableFixture()
        defer { try? fileManager.removeItem(at: fixture.rootURL) }
        let missingIdentity = "swx-missing-identity-\(UUID().uuidString)"
        let outputName = signedOutputFileName(
            productName: "fixture",
            identity: missingIdentity,
            identifier: "com.example.fixture"
        )
        let outputURL = fixture.sourceURL.deletingLastPathComponent().appendingPathComponent(outputName)
        try fileManager.copyItem(at: fixture.sourceURL, to: outputURL)

        do {
            _ = try runnerSign(fixture.runner, identity: missingIdentity, identifier: "com.example.fixture")
            Issue.record("Signing with a missing identity should fail even when a stale output exists")
        } catch SigningError.codesignFailed {
        } catch {
            Issue.record("Unexpected signing error: \(error)")
        }
    }


    @Test func renameFailureIsReportedAndTemporaryCopyIsRemoved() throws {
        let fileManager = FileManager.default
        let fixture = try makeExecutableFixture()
        defer { try? fileManager.removeItem(at: fixture.rootURL) }
        let identifier = "com.example.fixture"
        let outputName = signedOutputFileName(productName: "fixture", identity: "-", identifier: identifier)
        let outputURL = fixture.sourceURL.deletingLastPathComponent().appendingPathComponent(outputName)
        try fileManager.createDirectory(at: outputURL, withIntermediateDirectories: false)

        do {
            _ = try runnerSign(fixture.runner, identity: "-", identifier: identifier)
            Issue.record("Renaming over a directory should fail")
        } catch SigningError.renameFailed {
        } catch {
            Issue.record("Unexpected signing error: \(error)")
        }

        let siblings = try fileManager.contentsOfDirectory(atPath: fixture.sourceURL.deletingLastPathComponent().path)
        #expect(siblings.contains { $0.contains(".swx-signing-") } == false)
    }

    @Test func distinctSigningInputsUseDistinctOutputsAndSameInputsAreResigned() throws {
        let fileManager = FileManager.default
        let fixture = try makeExecutableFixture()
        defer { try? fileManager.removeItem(at: fixture.rootURL) }

        let firstPath = try runnerSign(fixture.runner, identity: "-", identifier: "com.example.one")
        let firstAttributes = try fileManager.attributesOfItem(atPath: firstPath)
        let firstInode = try #require(firstAttributes[.systemFileNumber] as? NSNumber)
        let secondPath = try runnerSign(fixture.runner, identity: "-", identifier: "com.example.two")
        let replacementPath = try runnerSign(fixture.runner, identity: "-", identifier: "com.example.one")
        let replacementAttributes = try fileManager.attributesOfItem(atPath: replacementPath)
        let replacementInode = try #require(replacementAttributes[.systemFileNumber] as? NSNumber)

        #expect(firstPath != secondPath)
        #expect(replacementPath == firstPath)
        #expect(replacementInode != firstInode)
    }

    private func runnerSign(_ runner: Runner, identity: String, identifier: String) throws -> String {
        try runner.signExecutable(named: "fixture", identity: identity, identifier: identifier)
    }

    private func makeExecutableFixture() throws -> (rootURL: URL, runner: Runner, sourceURL: URL) {
        let fileManager = FileManager.default
        let rootURL = fileManager.temporaryDirectory
            .appendingPathComponent("swx-signing-test-\(UUID().uuidString)", isDirectory: true)
        let sourceURL = rootURL
            .appendingPathComponent(".build/release", isDirectory: true)
            .appendingPathComponent("fixture")
        try fileManager.createDirectory(
            at: sourceURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try fileManager.copyItem(at: URL(fileURLWithPath: "/bin/echo"), to: sourceURL)
        return (rootURL, Runner(packagePath: rootURL.path), sourceURL)
    }

    private func runCodesignDisplay(at path: String) throws -> (status: Int32, stdout: String, stderr: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        process.arguments = ["-dv", path]
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        try process.run()
        process.waitUntilExit()
        let stdoutData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        let stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        return (
            process.terminationStatus,
            String(data: stdoutData, encoding: .utf8) ?? "",
            String(data: stderrData, encoding: .utf8) ?? ""
        )
    }
}
#endif
