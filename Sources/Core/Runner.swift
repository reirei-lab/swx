import Foundation
#if canImport(Darwin)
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
        let path = executablePath(name: executable)
        var argv: [UnsafeMutablePointer<CChar>?] = []
        defer {
            for pointer in argv {
                free(pointer)
            }
        }

        for argument in [path] + arguments {
            guard let pointer = strdup(argument) else {
                let code = errno
                throw ExecutableLaunchError(action: "allocate arguments for", path: path, code: code)
            }
            argv.append(pointer)
        }
        argv.append(nil)

        // Keep the launcher in the foreground process group by replacing it in place.
        execv(path, argv)
        let code = errno
        throw ExecutableLaunchError(action: "execute", path: path, code: code)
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
