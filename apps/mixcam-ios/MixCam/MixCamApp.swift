import SwiftUI

@main
struct MixCamApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var cameraManager = CameraManager()
    @StateObject private var wsClient = ControlWebSocketClient()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(cameraManager)
                .environmentObject(wsClient)
                .preferredColorScheme(.dark)
                .onAppear {
                    UIApplication.shared.isIdleTimerDisabled = true
                    wsClient.onTallyChanged = { state, lockOled in
                        Task { @MainActor in
                            cameraManager.tallyState = state
                            cameraManager.setOledLockMode(lockOled)
                        }
                    }
                    wsClient.onRecordingCommand = { shouldRecord, matchId in
                        Task { @MainActor in
                            if shouldRecord {
                                cameraManager.startRecording(matchId: matchId)
                            } else {
                                cameraManager.stopRecording()
                            }
                        }
                    }
                    wsClient.onFailoverPromoted = { promotedSlot in
                        Task { @MainActor in
                            if promotedSlot == wsClient.slot {
                                cameraManager.tallyState = .pgm
                            }
                        }
                    }
                    wsClient.onProtocolError = { code, name in
                        Task { @MainActor in
                            wsClient.lastStatus = "Ошибка \(code): \(name)"
                        }
                    }
                    wsClient.onCameraControl = { param, value in
                        Task { @MainActor in
                            cameraManager.applyRemoteControl(param: param, value: value)
                        }
                    }
                    wsClient.onCameraCue = { text, durationMs in
                        Task { @MainActor in
                            cameraManager.showCue(text: text, durationMs: durationMs)
                        }
                    }
                    wsClient.telemetryProvider = { [weak cameraManager, weak wsClient] in
                        if let rtt = wsClient?.measuredRttMs {
                            cameraManager?.updateNetworkRtt(rtt)
                        }
                        return cameraManager?.currentTelemetry()
                    }
                }
                .onDisappear {
                    UIApplication.shared.isIdleTimerDisabled = false
                    cameraManager.setOledLockMode(false)
                }
                .onChange(of: scenePhase) { _, newPhase in
                    if newPhase == .active {
                        UIApplication.shared.isIdleTimerDisabled = true
                    } else if newPhase == .background {
                        cameraManager.setOledLockMode(false)
                    }
                }
        }
    }
}
