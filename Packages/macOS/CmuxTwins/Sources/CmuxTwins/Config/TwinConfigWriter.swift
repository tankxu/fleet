import Foundation

/// Writes a twin's `config.json`: temp file (600) next to it → optional
/// preparation against the temp file (the wizard writes secrets, which
/// `secret.mjs` only accepts for paths the config names) → `check-config`
/// on exactly those bytes → `rename` over `config.json` only if the check passed.
///
/// When the check fails the temp file is deleted and `config.json` is untouched.
public struct TwinConfigWriter: Sendable {
    private let checker: @Sendable (String) async throws -> TwinCheckResult
    private let fileWriter: SecureFileWriter

    /// Creates a writer.
    ///
    /// - Parameters:
    ///   - checker: Runs `check-config` on a path (``TwinScripts/checkConfig(at:)``).
    ///   - fileWriter: The atomic writer.
    public init(checker: @escaping @Sendable (String) async throws -> TwinCheckResult, fileWriter: SecureFileWriter = SecureFileWriter()) {
        self.checker = checker
        self.fileWriter = fileWriter
    }

    /// Validates and, if valid, installs `document` at `url`.
    ///
    /// - Parameters:
    ///   - document: The complete config.
    ///   - url: The `config.json` to replace.
    ///   - beforeCheck: Runs with the temp file's path before `check-config` (the wizard
    ///     writes the new twin's secrets against it); throwing aborts without installing.
    /// - Returns: The check result; `ok` means the file was installed.
    /// - Throws: Encoding, I/O or script failures (nothing is installed then).
    @discardableResult
    public func write(_ document: JSONValue, to url: URL,
                      beforeCheck: (@Sendable (String) async throws -> Void)? = nil) async throws -> TwinCheckResult {
        let data = try document.serialized()
        let temp = try fileWriter.writeTemporary(data, besides: url, createDirectory: false)
        do {
            try await beforeCheck?(temp.path)
            let result = try await checker(temp.path)
            guard result.ok else {
                fileWriter.discard(temp)
                return result
            }
            try fileWriter.install(temp, at: url)
            return result
        } catch {
            fileWriter.discard(temp)
            throw error
        }
    }

    /// Reads a config file as a raw document (no defaults merged).
    public static func load(_ url: URL) throws -> JSONValue {
        try JSONValue.parse(Data(contentsOf: url))
    }
}
