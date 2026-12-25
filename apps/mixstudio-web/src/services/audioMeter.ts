/**
 * WebAudio RMS VU-meter & PFL (Pre-Fader Listen) helper for live WHEP streams.
 * Falls back cleanly to null/telemetry levels when no MediaStream audio track exists.
 */

export class StreamAudioMeter {
  private ctx: AudioContext | null = null;
  private analyser: AnalyserNode | null = null;
  private source: MediaStreamAudioSourceNode | null = null;
  private monitorGain: GainNode | null = null;
  private bins: Uint8Array<ArrayBuffer> | null = null;
  private currentStream: MediaStream | null = null;
  private pflEnabled = false;

  attach(stream: MediaStream | null): void {
    if (stream === this.currentStream) return;
    this.detach();
    this.currentStream = stream;
    if (!stream || stream.getAudioTracks().length === 0) return;

    try {
      const AudioCtx = window.AudioContext || (window as unknown as { webkitAudioContext: typeof AudioContext }).webkitAudioContext;
      if (!AudioCtx) return;
      const ctx = new AudioCtx();
      const source = ctx.createMediaStreamSource(stream);
      const analyser = ctx.createAnalyser();
      analyser.fftSize = 256;
      const monitorGain = ctx.createGain();
      monitorGain.gain.value = this.pflEnabled ? 1.0 : 0.0;

      source.connect(analyser);
      source.connect(monitorGain);
      monitorGain.connect(ctx.destination);

      this.ctx = ctx;
      this.source = source;
      this.analyser = analyser;
      this.monitorGain = monitorGain;
      this.bins = new Uint8Array(new ArrayBuffer(analyser.frequencyBinCount));
    } catch {
      this.detach();
    }
  }

  setPfl(enabled: boolean): void {
    this.pflEnabled = enabled;
    if (this.ctx && this.ctx.state === "suspended" && enabled) {
      this.ctx.resume().catch(() => {});
    }
    if (this.monitorGain) {
      this.monitorGain.gain.value = enabled ? 1.0 : 0.0;
    }
  }

  readLevelPct(): number | null {
    if (!this.analyser || !this.bins) return null;
    this.analyser.getByteTimeDomainData(this.bins);
    let sumSq = 0;
    for (let i = 0; i < this.bins.length; i++) {
      const norm = (this.bins[i] - 128) / 128;
      sumSq += norm * norm;
    }
    const rms = Math.sqrt(sumSq / this.bins.length);
    return Math.min(100, Math.max(0, Math.round(rms * 240)));
  }

  detach(): void {
    try {
      this.source?.disconnect();
      this.analyser?.disconnect();
      this.monitorGain?.disconnect();
      this.ctx?.close().catch(() => {});
    } catch {
      // Ignore cleanup errors
    }
    this.ctx = null;
    this.source = null;
    this.analyser = null;
    this.monitorGain = null;
    this.bins = null;
    this.currentStream = null;
  }
}
