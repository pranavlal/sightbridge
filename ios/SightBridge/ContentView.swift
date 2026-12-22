import SwiftUI

struct ContentView: View {
    @Bindable var model: WearablesModel
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationStack {
            Form {
                Section("Meta glasses") {
                    LabeledContent("Registration", value: model.registration)
                    LabeledContent("Available devices", value: model.devices)
                    Button("Connect to Meta AI") { model.register() }
                        .accessibilityHint("Opens Meta AI to register SightBridge")
                    Button("Disconnect from Meta AI") { model.unregister() }
                    LabeledContent("Session", value: model.sessionStatus)
                    Button("Start glasses session") { model.startSession() }
                        .disabled(model.isConnected)
                    Button("End glasses session") { model.endSession() }
                        .disabled(!model.isConnected)
                }
                Section("Camera") {
                    LabeledContent("Stream", value: model.streamStatus)
                    Button("Start camera stream") { model.startStream() }
                        .disabled(!model.isConnected || model.isStreaming)
                        .accessibilityHint("May open Meta AI to request glasses camera permission")
                    Button("Stop camera stream") { model.stopStream() }
                        .disabled(!model.isStreaming)
                    Toggle("Sonify camera frames", isOn: Binding(
                        get: { model.sonificationEnabled },
                        set: { model.setSonification($0) }
                    ))
                    .accessibilityHint("Turns camera brightness into a left to right stereo sound sweep")
                }
                Section("Frame reception") {
                    LabeledContent("Total frames", value: "\(model.frameCount)")
                    LabeledContent("Frames per second", value: "\(model.framesPerSecond)")
                    LabeledContent("Last frame", value: model.lastFrame)
                }
                Section("Mock Device Kit") {
                    Text("Pair simulated glasses and use the phone's rear camera as their feed. Camera permission is requested by iOS.")
                    Button("Enable mock devices") { model.enableMock() }
                        .disabled(model.mockEnabled)
                    Button("Pair mock glasses") { model.pairMock() }
                        .disabled(!model.mockEnabled)
                    Button("Disable mock devices") { model.disableMock() }
                        .disabled(!model.mockEnabled)
                }
                Section("Diagnostics") {
                    if model.logEntries.isEmpty {
                        Text("No events yet")
                    } else {
                        ForEach(Array(model.logEntries.enumerated()), id: \.offset) { _, entry in
                            Text(entry).font(.footnote).accessibilityLabel(entry)
                        }
                    }
                }
            }
            .navigationTitle("SightBridge")
            .alert("SightBridge error", isPresented: Binding(
                get: { model.errorMessage != nil },
                set: { if !$0 { model.errorMessage = nil } }
            )) {
                Button("OK") { model.errorMessage = nil }
            } message: {
                Text(model.errorMessage ?? "Unknown error")
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .background { model.endSession() }
            }
        }
    }
}
