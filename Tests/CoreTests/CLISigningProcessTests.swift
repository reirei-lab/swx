#if canImport(Darwin)
import Darwin
import Foundation
import Testing
@testable import Core

struct CLISigningProcessTests {
    @Test func signedExecutionUsesAdhocCopyAndPreservesProcessBehavior() throws {
        let fileManager = FileManager.default
        let fixture = try CLIIntegrationFixture.create()
        defer { try? fileManager.removeItem(at: fixture.tempRootURL) }
        try fixture.buildProduct()

        let originalData = try Data(contentsOf: fixture.productURL)
        let originalAttributes = try fileManager.attributesOfItem(atPath: fixture.productURL.path)
        let originalInode = try #require(originalAttributes[.systemFileNumber] as? NSNumber)
        let identifier = "com.example.fixture"

        let launch = try fixture.launch(signingIdentity: "-", signingIdentifier: identifier)
        var fixturePID: pid_t?
        defer { terminate(launch, fixturePID: fixturePID) }

        let executablePID = try waitForFixturePID(launch)
        fixturePID = executablePID
        #expect(executablePID == launch.process.processIdentifier)
        #expect(launch.stdoutContents() == "\(executablePID)\n")

        let signedURL = fixture.productURL.deletingLastPathComponent()
            .appendingPathComponent(signedOutputFileName(
                productName: "fixture",
                identity: "-",
                identifier: identifier
            ))
        try #require(fileManager.fileExists(atPath: signedURL.path), "signed output must exist")
        #expect(access(signedURL.path, X_OK) == 0)
        let display = try runCodesignDisplay(at: signedURL.path)
        #expect(display.status == 0)
        #expect(display.output.contains("Identifier=\(identifier)"))
        #expect(display.output.contains("Signature=adhoc"))

        #expect(try Data(contentsOf: fixture.productURL) == originalData)
        let unchangedAttributes = try fileManager.attributesOfItem(atPath: fixture.productURL.path)
        #expect(unchangedAttributes[.systemFileNumber] as? NSNumber == originalInode)

        try interruptProcessGroupAndExpectFixtureExit(launch, fixturePID: executablePID)
    }

    @Test func signedExecutionPropagatesNormalExitStatus() throws {
        let fileManager = FileManager.default
        let fixture = try CLIIntegrationFixture.create(exitStatus: "7")
        defer { try? fileManager.removeItem(at: fixture.tempRootURL) }
        try fixture.buildProduct()

        let launch = try fixture.launch(signingIdentity: "-", signingIdentifier: "com.example.fixture")
        defer { terminate(launch) }

        let executablePID = try waitForFixturePID(launch)
        try waitForProcessExit(launch.process, timeout: 5)
        #expect(launch.process.terminationReason == .exit)
        #expect(launch.process.terminationStatus == 7)
        #expect(launch.stdoutContents() == "\(executablePID)\n")
    }

    @Test func missingSigningIdentityDoesNotLaunchOrUseStaleOutput() throws {
        let fileManager = FileManager.default
        let fixture = try CLIIntegrationFixture.create()
        defer { try? fileManager.removeItem(at: fixture.tempRootURL) }
        try fixture.buildProduct()

        let missingIdentity = "swx-missing-identity-\(UUID().uuidString)"
        let identifier = "com.example.fixture"
        let staleOutputURL = fixture.productURL.deletingLastPathComponent()
            .appendingPathComponent(signedOutputFileName(
                productName: "fixture",
                identity: missingIdentity,
                identifier: identifier
            ))
        try fileManager.copyItem(at: fixture.productURL, to: staleOutputURL)

        let launch = try fixture.launch(signingIdentity: missingIdentity, signingIdentifier: identifier)
        defer { terminate(launch) }

        try waitForProcessExit(launch.process, timeout: 10)
        #expect(launch.process.terminationStatus != 0)
        #expect(launch.stdoutContents().isEmpty)
        #expect(launch.stderrContents().contains("no identity found"))
    }

    @Test func reSigningAtomicallyReplacesOutputWithoutAffectingRunningProcess() throws {
        let fileManager = FileManager.default
        let fixture = try CLIIntegrationFixture.create()
        defer { try? fileManager.removeItem(at: fixture.tempRootURL) }
        try fixture.buildProduct()

        let firstIdentifier = "com.example.one"
        let secondIdentifier = "com.example.two"

        let firstLaunch = try fixture.launch(signingIdentity: "-", signingIdentifier: firstIdentifier)
        var firstPID: pid_t?
        defer { terminate(firstLaunch, fixturePID: firstPID) }
        let firstExecutablePID = try waitForFixturePID(firstLaunch)
        firstPID = firstExecutablePID

        let firstOutputURL = fixture.productURL.deletingLastPathComponent()
            .appendingPathComponent(signedOutputFileName(
                productName: "fixture",
                identity: "-",
                identifier: firstIdentifier
            ))
        let firstAttributes = try fileManager.attributesOfItem(atPath: firstOutputURL.path)
        let firstInode = try #require(firstAttributes[.systemFileNumber] as? NSNumber)

        let secondLaunch = try fixture.launch(signingIdentity: "-", signingIdentifier: firstIdentifier)
        var secondPID: pid_t?
        defer { terminate(secondLaunch, fixturePID: secondPID) }
        secondPID = try waitForFixturePID(secondLaunch)

        let replacementAttributes = try fileManager.attributesOfItem(atPath: firstOutputURL.path)
        let replacementInode = try #require(replacementAttributes[.systemFileNumber] as? NSNumber)
        #expect(replacementInode != firstInode)
        #expect(processIsRunning(firstLaunch.process))

        let otherLaunch = try fixture.launch(signingIdentity: "-", signingIdentifier: secondIdentifier)
        var otherPID: pid_t?
        defer { terminate(otherLaunch, fixturePID: otherPID) }
        otherPID = try waitForFixturePID(otherLaunch)
        let secondOutputURL = fixture.productURL.deletingLastPathComponent()
            .appendingPathComponent(signedOutputFileName(
                productName: "fixture",
                identity: "-",
                identifier: secondIdentifier
            ))
        #expect(secondOutputURL.path != firstOutputURL.path)
        #expect(fileManager.fileExists(atPath: secondOutputURL.path))
        #expect(processIsRunning(firstLaunch.process))

        try interruptProcessGroupAndExpectFixtureExit(firstLaunch, fixturePID: firstExecutablePID)
    }
}
#endif
