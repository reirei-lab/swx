# swx

A Swift package runner similar to npx. Run Swift packages directly from GitHub without manual cloning or installation.

## Usage

```bash
# Basic usage
swx owner/repo

# With version/tag/branch
swx owner/repo@v1.0.0
swx owner/repo@main

# Specify executable (required if package has multiple executables)
swx owner/repo --exec toolname

# Pass arguments to the executable
swx apple/swift-format --exec swift-format -- --help

# Sign the executable before running it (macOS only)
swx owner/repo \
  --sign-identity "Developer ID Application: Example Name (TEAMID)" \
  --sign-identifier com.example.tool -- [arguments]

# Ad-hoc signing for local tests
swx owner/repo --sign-identity=- --sign-identifier=com.example.tool -- [arguments]
```

## Installation

```bash
curl -fsSL https://raw.githubusercontent.com/hiragram/swx/main/install.sh | bash
```

You can also specify a custom install directory:

```bash
INSTALL_DIR=~/.local/bin curl -fsSL https://raw.githubusercontent.com/hiragram/swx/main/install.sh | bash
```

To uninstall, remove the binary and cache directory:

```bash
rm /usr/local/bin/swx
rm -rf ~/.swx
```

## How it works

1. Parses the package specification (`owner/repo[@version]`)
2. Clones the repository to `~/.swx/cache/<owner>/<repo>/<version>`
3. Builds the package with `swift build -c release`
4. Runs the executable with any provided arguments

Subsequent runs use the cached repository, fetching updates as needed.

## macOS code signing

`--sign-identity` and `--sign-identifier` are an explicit opt-in for macOS. They must be specified together, must not be empty, and cannot be combined with `--list-executables`. On non-macOS platforms, specifying them is an error. When they are omitted, swx runs the built executable exactly as before.

When enabled, swx copies the resolved executable into a unique temporary file in the same directory, signs that copy with `/usr/bin/codesign`, and atomically places it at `.swx-signed-<SHA-256>` in that directory. The original build product is not modified. The hash input includes the product name, signing identity, and signing identifier, so different signing inputs use different outputs. swx signs a fresh copy on every launch, even when an output for the same signing input already exists.

Only use this option with packages you trust. swx does not obtain, install, or store certificates or keys, does not manage Keychain entries, does not add repository- or environment-based implicit signing configuration, and does not notarize the executable. The selected signing identity must already exist and be usable non-interactively by the user running swx. Use a stable, explicit identifier.

For persistent Keychain identification, use an appropriate stable signing identity such as a Developer ID Application certificate. The ad-hoc identity `-` is accepted for local testing, but ad-hoc signatures do not provide a stable signing identity sufficient for persistent Keychain item identification across replacement binaries.

Arguments after `--` are still passed to the target executable unchanged. The target keeps the caller's working directory, environment, standard input, standard output, standard error, exit status, and signal behavior because swx replaces its own process with the signed executable instead of starting a separate child process.

## Examples

```bash
# Run swift-format
swx apple/swift-format --exec swift-format -- --version

# Run a specific version
swx apple/swift-format@0.50.0 --exec swift-format -- lint Sources/

# Run a package with a single executable (no --exec needed)
swx owner/single-executable-repo
```

## Requirements

- macOS 13.0+
- Swift 6.0+
- Git

## License

MIT
