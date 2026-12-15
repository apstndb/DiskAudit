import Foundation

// Use the application's actual decoder and avoid printing private labels.
@main
struct ValidateProfile {
    static func main() {
        do {
            let url = URL(fileURLWithPath: CommandLine.arguments[1])
            _ = try Profile(data: Data(contentsOf: url))
        } catch {
            print("Invalid DiskAudit profile. Check the version, labels, exclusions and report group.")
            exit(1)
        }
    }
}
