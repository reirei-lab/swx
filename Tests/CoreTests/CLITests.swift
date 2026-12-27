import Testing
@testable import Core

struct CLITests {
    @Test func determineActionWithListExecutablesFlag() {
        let action = determineAction(
            listExecutablesFlag: true,
            specifiedExec: nil,
            executables: ["tool1", "tool2"],
            arguments: []
        )
        #expect(action == .listExecutables(["tool1", "tool2"]))
    }

    @Test func determineActionWithSpecifiedExec() {
        let action = determineAction(
            listExecutablesFlag: false,
            specifiedExec: "tool1",
            executables: ["tool1", "tool2"],
            arguments: ["--help"]
        )
        #expect(action == .run(executable: "tool1", arguments: ["--help"]))
    }

    @Test func determineActionWithSingleExecutable() {
        let action = determineAction(
            listExecutablesFlag: false,
            specifiedExec: nil,
            executables: ["onlyone"],
            arguments: []
        )
        #expect(action == .run(executable: "onlyone", arguments: []))
    }

    @Test func determineActionWithMultipleExecutablesAndNoneSpecified() {
        let action = determineAction(
            listExecutablesFlag: false,
            specifiedExec: nil,
            executables: ["tool1", "tool2"],
            arguments: []
        )
        #expect(action == .listExecutables(["tool1", "tool2"]))
    }

    @Test func signingOptionsAreOptional() throws {
        let command = try SwxCommand.parse(["owner/repo"])

        #expect(command.signIdentity == nil)
        #expect(command.signIdentifier == nil)
    }

    @Test func signingOptionsCanBeSpecifiedTogether() throws {
        let command = try SwxCommand.parse([
            "owner/repo",
            "--sign-identity", "-",
            "--sign-identifier", "com.example.tool",
        ])

        #expect(command.signIdentity == "-")
        #expect(command.signIdentifier == "com.example.tool")
    }

    @Test func signingOptionsCanUseEqualsSyntax() throws {
        let command = try SwxCommand.parse([
            "owner/repo",
            "--sign-identity=-",
            "--sign-identifier=com.example.tool",
        ])

        #expect(command.signIdentity == "-")
        #expect(command.signIdentifier == "com.example.tool")
    }

    @Test(arguments: [
        ["owner/repo", "--sign-identity", "identity"],
        ["owner/repo", "--sign-identifier", "com.example.tool"],
        ["owner/repo", "--sign-identity", "", "--sign-identifier", "com.example.tool"],
        ["owner/repo", "--sign-identity", "identity", "--sign-identifier", ""],
        ["owner/repo", "--sign-identity", "identity", "--sign-identifier", "com.example.tool", "--list-executables"],
    ])
    func invalidSigningCombinationsAreRejected(arguments: [String]) {
        #expect(throws: (any Error).self) {
            try SwxCommand.parse(arguments)
        }
    }

    @Test func signingOptionNamesAfterSeparatorArePassedThrough() throws {
        let command = try SwxCommand.parse([
            "owner/repo",
            "--sign-identity", "actual-identity",
            "--sign-identifier", "com.example.actual",
            "--",
            "--sign-identity", "target-identity",
            "--sign-identifier", "com.example.target",
        ])
        let passedArguments = command.arguments.first == "--" ? Array(command.arguments.dropFirst()) : command.arguments

        #expect(command.signIdentity == "actual-identity")
        #expect(command.signIdentifier == "com.example.actual")
        #expect(passedArguments == [
            "--sign-identity", "target-identity",
            "--sign-identifier", "com.example.target",
        ])
    }
}
