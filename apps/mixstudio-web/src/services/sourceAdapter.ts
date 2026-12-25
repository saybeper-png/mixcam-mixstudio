/**
 * Architectural seam (ADR-006): unified input source abstraction for MixStudio slots 1..9.
 * Allows plugging SRT, WHEP, NDI, UVC/HDMI, local MP4 clips, or HTML5 scenes without
 * changing the Operator / Switcher UI.
 */

export type SourceKind = "srt" | "whep" | "ndi" | "uvc" | "media_clip" | "html5" | "simulator";

export type SourceStatus = "idle" | "connecting" | "live" | "error" | "offline";

export interface SourceDescriptor {
  slot: number; // 1..9
  kind: SourceKind;
  label: string;
  uri?: string;
  metadata?: Record<string, string | number | boolean>;
}

export interface ISourceAdapter {
  readonly descriptor: SourceDescriptor;
  readonly status: SourceStatus;
  connect(): Promise<void>;
  disconnect(): Promise<void>;
  getMediaStream(): MediaStream | null;
  onStatusChange?(cb: (status: SourceStatus, error?: string) => void): () => void;
}

export class StubSourceAdapter implements ISourceAdapter {
  public readonly descriptor: SourceDescriptor;
  private _status: SourceStatus = "idle";
  private listeners = new Set<(status: SourceStatus, error?: string) => void>();

  constructor(descriptor: SourceDescriptor) {
    this.descriptor = descriptor;
  }

  get status(): SourceStatus {
    return this._status;
  }

  async connect(): Promise<void> {
    this.setStatus("connecting");
    // Concrete adapters (WHEP, NDI bridge, MediaClip player, UVC) attach real streams here.
    this.setStatus("live");
  }

  async disconnect(): Promise<void> {
    this.setStatus("offline");
  }

  getMediaStream(): MediaStream | null {
    return null;
  }

  onStatusChange(cb: (status: SourceStatus, error?: string) => void): () => void {
    this.listeners.add(cb);
    return () => this.listeners.delete(cb);
  }

  private setStatus(next: SourceStatus, error?: string): void {
    this._status = next;
    this.listeners.forEach((cb) => cb(next, error));
  }
}

export class SourceRegistry {
  private adapters = new Map<number, ISourceAdapter>();

  register(adapter: ISourceAdapter): void {
    if (adapter.descriptor.slot < 1 || adapter.descriptor.slot > 9) {
      throw new RangeError(`Source slot must be in 1..9, got ${adapter.descriptor.slot}`);
    }
    this.adapters.set(adapter.descriptor.slot, adapter);
  }

  get(slot: number): ISourceAdapter | undefined {
    return this.adapters.get(slot);
  }

  list(): ISourceAdapter[] {
    return Array.from(this.adapters.values()).sort((a, b) => a.descriptor.slot - b.descriptor.slot);
  }

  unregister(slot: number): void {
    this.adapters.delete(slot);
  }
}

/**
 * Real USB UVC / HDMI-to-USB capture card adapter using browser MediaDevices API.
 */
export class UvcCameraSourceAdapter implements ISourceAdapter {
  public readonly descriptor: SourceDescriptor;
  private _status: SourceStatus = "idle";
  private stream: MediaStream | null = null;
  private listeners = new Set<(status: SourceStatus, error?: string) => void>();

  constructor(slot: number, label = "UVC / HDMI", private readonly deviceId?: string) {
    this.descriptor = { slot, kind: "uvc", label };
  }

  get status(): SourceStatus {
    return this._status;
  }

  async connect(): Promise<void> {
    this.setStatus("connecting");
    try {
      const videoConstraint: MediaTrackConstraints = this.deviceId
        ? { deviceId: { exact: this.deviceId }, width: { ideal: 1920 }, height: { ideal: 1080 }, frameRate: { ideal: 60 } }
        : { width: { ideal: 1920 }, height: { ideal: 1080 }, frameRate: { ideal: 60 } };
      this.stream = await navigator.mediaDevices.getUserMedia({ video: videoConstraint, audio: true });
      this.setStatus("live");
    } catch (err) {
      this.setStatus("error", err instanceof Error ? err.message : String(err));
      throw err;
    }
  }

  async disconnect(): Promise<void> {
    this.stream?.getTracks().forEach((t) => t.stop());
    this.stream = null;
    this.setStatus("offline");
  }

  getMediaStream(): MediaStream | null {
    return this.stream;
  }

  onStatusChange(cb: (status: SourceStatus, error?: string) => void): () => void {
    this.listeners.add(cb);
    return () => this.listeners.delete(cb);
  }

  private setStatus(next: SourceStatus, error?: string): void {
    this._status = next;
    this.listeners.forEach((cb) => cb(next, error));
  }
}
