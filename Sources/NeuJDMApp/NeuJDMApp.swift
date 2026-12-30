import SwiftUI
import NeuJDMCore

@main
struct NeuJDMApp: App {
    var body: some Scene {
        WindowGroup("NeuJDM") {
            ContentView()
        }
        .defaultSize(width: 720, height: 480)
    }
}

private struct ContentView: View {
    var body: some View {
        VStack(spacing: 12) {
            Text("NeuJDM")
                .font(.largeTitle)
            Text("Native macOS scaffold — version \(NeuJDM.version)")
                .font(.body)
            Text("Discovery, downloads and transfer are not implemented in this scaffold.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(32)
        .frame(minWidth: 480, minHeight: 320)
    }
}
