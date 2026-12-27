#if canImport(Darwin)
import Darwin
import Foundation
import Testing

struct CLIProcessTests {
    @Test func interruptReachesFinalExecutableWithoutOrphaningIt() throws {
        let fileManager = FileManager.default
        let fixture = try CLIIntegrationFixture.create()
        defer { try? fileManager.removeItem(at: fixture.tempRootURL) }
        try fixture.removePreparedCache()

        let launch = try fixture.launch()
        var fixturePID: pid_t?
        defer { terminate(launch, fixturePID: fixturePID) }

        let executablePID = try waitForFixturePID(launch)
        fixturePID = executablePID
        try interruptProcessGroupAndExpectFixtureExit(launch, fixturePID: executablePID)
    }
}
#endif
