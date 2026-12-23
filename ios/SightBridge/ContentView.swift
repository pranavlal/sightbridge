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
                        .disabled(model.isStreaming)
                        .accessibilityHint("Uses Meta glasses when connected, otherwise the rear phone camera")
                    Button("Stop camera stream") { model.stopStream() }
                        .disabled(!model.isStreaming)
                    Toggle("Stereo vision", isOn: Binding(
                        get: { model.stereoEnabled },
                        set: { model.setStereo($0) }
                    ))
                    .accessibilityHint("Uses two rear phone cameras when supported; otherwise uses the widest camera")
                    LabeledContent("Phone stereo support", value: model.stereoAvailable ? "Available" : "Unavailable")
                    Toggle("Sonify camera frames", isOn: Binding(
                        get: { model.sonificationEnabled },
                        set: { model.setSonification($0) }
                    ))
                    .accessibilityHint("Turns brightness into sound; stereo vision sends one camera view to each ear")
                    if let left = model.previewLeft {
                        HStack(spacing: 4) {
                            Image(uiImage: left)
                                .resizable()
                                .scaledToFit()
                                .accessibilityLabel(model.previewRight == nil ? "Camera preview" : "First camera preview")
                            if let right = model.previewRight {
                                Image(uiImage: right)
                                    .resizable()
                                    .scaledToFit()
                                    .accessibilityLabel("Second camera preview")
                            }
                        }
                        .frame(maxHeight: 180)
                    }
                }
                Section("Frame reception") {
                    LabeledContent("Total frames", value: "\(model.frameCount)")
                    LabeledContent("Frames per second", value: "\(model.framesPerSecond)")
                    LabeledContent("Last frame", value: model.lastFrame)
                }
                Section("AI") {
                    Button("Start AI Processing") { model.startAI() }
                        .disabled(model.aiRunning)
                    Button("Stop AI Processing") { model.stopAI() }
                        .disabled(!model.aiRunning)
                    Text(model.aiDescription)
                        .accessibilityLabel("AI result: \(model.aiDescription)")
                    if let alert = model.aiCollisionAlert {
                        Text(alert).foregroundStyle(.red)
                    }
                    if let error = model.aiError {
                        Text(error).foregroundStyle(.red)
                    }
                    LabeledContent("Analyses", value: "\(model.aiProcessedFrames)")
                    LabeledContent("Last analysis", value: model.aiLastInference)
                    LabeledContent("Analysis trigger", value: model.aiTrigger)
                    Text("Recognition and foreground regions run on this iPhone. Distance estimates are unavailable. Results do not establish a safe route.")
                        .font(.footnote)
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
                if phase == .active { model.setSceneActive(true) }
                if phase == .background { model.setSceneActive(false) }
            }
        }
    }
}
