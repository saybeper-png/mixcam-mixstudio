/**
 * Hybrid Video Engine seam (Variant A: Tauri v2 + pluggable background engine).
 *
 * Today: `BrowserWhepEngine` handles live preview + FFmpeg Replay Worker handles PGM/clips.
 * Future: Drop-in `LibObsEngine` or `GStreamerEngine` inside Tauri v2 sidecar to unlock
 *         <80ms native SRT mixing, NDI output, Virtual Camera, and GPU Stinger transitions
 *         without rewriting React UI components.
 */

export type VideoEngineKind = "browser-whep" | "libobs" | "gstreamer";

export interface VideoEngineCapabilities {
  kind: VideoEngineKind;
  nativeSrtIngest: boolean;
  ndiOutput: boolean;
  virtualCamera: boolean;
  gpuStinger: boolean;
}

export interface IVideoEngine {
  readonly capabilities: VideoEngineCapabilities;
  isAvailable(): Promise<boolean>;
}

export class BrowserWhepEngine implements IVideoEngine {
  readonly capabilities: VideoEngineCapabilities = {
    kind: "browser-whep",
    nativeSrtIngest: false,
    ndiOutput: false,
    virtualCamera: false,
    gpuStinger: false,
  };

  async isAvailable(): Promise<boolean> {
    return typeof window !== "undefined";
  }
}

export async function detectActiveVideoEngine(): Promise<VideoEngineCapabilities> {
  const win = window as unknown as {
    __TAURI__?: { core?: { invoke?: (cmd: string) => Promise<{ backend?: string; ndi_ready?: boolean; virtual_cam_ready?: boolean }> } };
  };
  if (win.__TAURI__?.core?.invoke) {
    try {
      const status = await win.__TAURI__.core.invoke("get_engine_status");
      if (status?.backend === "libobs") {
        return {
          kind: "libobs",
          nativeSrtIngest: true,
          ndiOutput: Boolean(status.ndi_ready),
          virtualCamera: Boolean(status.virtual_cam_ready),
          gpuStinger: true,
        };
      }
      if (status?.backend === "gstreamer") {
        return {
          kind: "gstreamer",
          nativeSrtIngest: true,
          ndiOutput: Boolean(status.ndi_ready),
          virtualCamera: Boolean(status.virtual_cam_ready),
          gpuStinger: true,
        };
      }
    } catch {
      // Fallback to browser WHEP engine
    }
  }
  return new BrowserWhepEngine().capabilities;
}
