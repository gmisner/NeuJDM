import Foundation
import NeuJDMCore

@main
struct NeuJDMBackgroundAgent {
    static func main() {
        let arguments = CommandLine.arguments.dropFirst()

        if arguments.contains("--version") {
            print("NeuJDMBackgroundAgent \(NeuJDM.version)")
            return
        }

        if arguments.contains("--check") {
            print("NeuJDMBackgroundAgent ready (scaffold; no scheduler or media writes)")
            return
        }

        print("NeuJDMBackgroundAgent \(NeuJDM.version) idle (scaffold; use --check or --version)")
        RunLoop.main.run()
    }
}
