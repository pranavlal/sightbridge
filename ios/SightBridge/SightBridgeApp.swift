import MWDATCore
import SwiftUI

@main
struct SightBridgeApp: App {
    @State private var model: WearablesModel

    init() {
        do {
            try Wearables.configure()
        } catch {
            NSLog("[SightBridge] DAT configuration failed: \(error)")
        }
        _model = State(wrappedValue: WearablesModel())
    }

    var body: some Scene {
        WindowGroup {
            ContentView(model: model)
                .onOpenURL { url in model.handleURL(url) }
        }
    }
}
