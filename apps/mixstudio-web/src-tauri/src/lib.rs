use serde::Serialize;

#[derive(Serialize)]
struct EngineStatus {
    backend: &'static str,
    version: &'static str,
    ndi_ready: bool,
    virtual_cam_ready: bool,
    hint: &'static str,
}

/// Tauri command exposing the active hybrid video engine backend seam (browser-whep / libobs / gstreamer).
#[tauri::command]
fn get_engine_status() -> EngineStatus {
    EngineStatus {
        backend: "browser-whep+ffmpeg-worker",
        version: "1.5.0",
        ndi_ready: false,
        virtual_cam_ready: false,
        hint: "Drop libobs or GStreamer sidecar into src-tauri/binaries to enable NDI/Virtual Camera.",
    }
}

#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    tauri::Builder::default()
        .invoke_handler(tauri::generate_handler![get_engine_status])
        .run(tauri::generate_context!())
        .expect("error while running MixStudio desktop application");
}
