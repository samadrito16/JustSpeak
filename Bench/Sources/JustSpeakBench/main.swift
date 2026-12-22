import Darwin
import Foundation

do {
    let code = try await BenchCLI.run(arguments: Array(CommandLine.arguments.dropFirst()))
    exit(Int32(code))
} catch {
    let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    FileHandle.standardError.write(Data("justspeak-bench: \(message)\n".utf8))
    exit(2)
}
