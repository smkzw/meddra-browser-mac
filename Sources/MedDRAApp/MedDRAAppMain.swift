import SwiftUI
import MedDRACore

@main
struct MedDRAAppMain: App {
    var body: some Scene {
        WindowGroup("MedDRA 智能编码") {
            VStack(spacing: 16) {
                Image(systemName: "cross.case").font(.largeTitle)
                Text("MedDRA 智能编码").font(.title2)
                Text("原生工作站开发中，暂不提供临床编码。")
                    .foregroundStyle(.secondary)
            }
            .frame(minWidth: 720, minHeight: 480)
        }
        .windowStyle(.hiddenTitleBar)
    }
}
