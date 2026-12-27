import Foundation
#if canImport(Darwin)
import CryptoKit
import Darwin
#else
import Glibc
#endif

public enum ProductType: Sendable {
    case executable
    case library
}

public struct ProductInfo: Sendable {
    public let name: String
    public let type: ProductType

    public init(name: String, type: ProductType) {
        self.name = name
        self.type = type
    }
}

enum SigningError: Error, Equatable {
    case unsupportedPlatform
    case codesignFailed(Int32)
    case renameFailed(source: String, destination: String, code: Int32)
}

extension SigningError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .unsupportedPlatform:
            return "Explicit code signing is supported only on macOS"
        case .codesignFailed(let status):
            return "codesign failed with exit status \(status)"
        case .renameFailed(let source, let destination, let code):
            return "Could not move signed executable from '\(source)' to '\(destination)': \(String(cString: strerror(code)))"
        }
    }
}

#if canImport(Darwin)
func signedOutputFileName(productName: String, identity: String, identifier: String) -> String {
    let input = [productName, identity, identifier].joined(separator: "\0")
    let digest = SHA256.hash(data: Data(input.utf8))
    let hex = digest.map { String(format: "%02x", $0) }.joined()
    return ".swx-signed-\(hex)"
}
#endif

public enum RunnerError: Error {
    case multipleExecutables([String])
    case noExecutables
    case buildFailed(String)
}

private struct ExecutableLaunchError: LocalizedError, CustomStringConvertible {
    let action: String
    let path: String
    let code: Int32

    var description: String {
        "Could not \(action) '\(path)': \(String(cString: strerror(code)))"
    }

    var errorDescription: String? { description }
}

public struct Runner: Sendable {
    public let packagePath: String

    public init(packagePath: String) {
        self.packagePath = packagePath
    }

    public var buildCommand: [String] {
        ["swift", "build", "-c", "release"]
    }

    public func executablePath(name: String) -> String {
        "\(packagePath)/.build/release/\(name)"
    }

    public func resolveExecutable(specified: String?, products: [ProductInfo]) throws -> String {
        if let specified {
            return specified
        }

        let executables = products.filter { $0.type == .executable }

        if executables.isEmpty {
            throw RunnerError.noExecutables
        }

        if executables.count > 1 {
            throw RunnerError.multipleExecutables(executables.map(\.name))
        }

        return executables[0].name
    }

    public func build() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/swift")
        process.arguments = ["build", "-c", "release"]
        process.currentDirectoryURL = URL(fileURLWithPath: packagePath)

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        try process.run()
        process.waitUntilExit()

        if process.terminationStatus != 0 {
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            let output = String(data: data, encoding: .utf8) ?? ""
            throw RunnerError.buildFailed(output)
        }
    }

    public func replaceProcess(executable: String, arguments: [String]) throws -> Never {
        try replaceProcess(executable: executable, arguments: arguments, executionPath: nil)
    }

    func replaceProcess(
        executable: String,
        arguments: [String],
        executionPath: String?
    ) throws -> Never {
        let productPath = executablePath(name: executable)
        let launchPath = executionPath ?? productPath

        var argv: [UnsafeMutablePointer<CChar>?] = []
        defer {
            for pointer in argv {
                free(pointer)
            }
        }

        for argument in [productPath] + arguments {
            guard let pointer = strdup(argument) else {
                let code = errno
                throw ExecutableLaunchError(action: "allocate arguments for", path: launchPath, code: code)
            }
            argv.append(pointer)
        }
        argv.append(nil)

        // Keep the foreground process group and inherited stdio (including for MCP).
        execv(launchPath, argv)
        let code = errno
        throw ExecutableLaunchError(action: "execute", path: launchPath, code: code)
    }

    func signExecutable(named name: String, identity: String, identifier: String) throws -> String {
        #if canImport(Darwin)
        let sourceURL = URL(fileURLWithPath: executablePath(name: name)).resolvingSymlinksInPath()
        let directoryURL = sourceURL.deletingLastPathComponent()
        let temporaryURL = directoryURL.appendingPathComponent(
            ".\(sourceURL.lastPathComponent).swx-signing-\(UUID().uuidString)"
        )
        var didRename = false
        defer {
            if didRename == false {
                try? FileManager.default.removeItem(at: temporaryURL)
            }
        }

        try FileManager.default.copyItem(at: sourceURL, to: temporaryURL)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        process.arguments = [
            "--force",
            "--sign", identity,
            "--identifier", identifier,
            "--timestamp=none",
            temporaryURL.path,
        ]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.standardError

        try process.run()
        process.waitUntilExit()

        guard process.terminationStatus == 0 else {
            throw SigningError.codesignFailed(process.terminationStatus)
        }

        let outputURL = directoryURL.appendingPathComponent(
            signedOutputFileName(productName: name, identity: identity, identifier: identifier)
        )
        let renameStatus = temporaryURL.path.withCString { source in
            outputURL.path.withCString { destination in
                rename(source, destination)
            }
        }
        guard renameStatus == 0 else {
            let code = errno
            throw SigningError.renameFailed(
                source: temporaryURL.path,
                destination: outputURL.path,
                code: code
            )
        }
        didRename = true
        return outputURL.path
        #else
        throw SigningError.unsupportedPlatform
        #endif
    }

    public func fetchProducts() throws -> [ProductInfo] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/swift")
        process.arguments = ["package", "describe", "--type", "json"]
        process.currentDirectoryURL = URL(fileURLWithPath: packagePath)

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice

        try process.run()
        process.waitUntilExit()

        let data = pipe.fileHandleForReading.readDataToEndOfFile()

        struct PackageDescription: Decodable {
            struct Product: Decodable {
                let name: String
                let type: [String: JSONValue]

                enum JSONValue: Decodable {
                    case null
                    case array([String])

                    init(from decoder: Decoder) throws {
                        let container = try decoder.singleValueContainer()
                        if container.decodeNil() {
                            self = .null
                        } else if let array = try? container.decode([String].self) {
                            self = .array(array)
                        } else {
                            self = .null
                        }
                    }
                }

                var isExecutable: Bool {
                    type.keys.contains("executable")
                }
            }
            let products: [Product]
        }

        let description = try JSONDecoder().decode(PackageDescription.self, from: data)
        return description.products.map { product in
            let type: ProductType = product.isExecutable ? .executable : .library
            return ProductInfo(name: product.name, type: type)
        }
    }
}
