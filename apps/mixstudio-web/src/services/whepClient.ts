/**
 * WebRTC WHEP client for MediaMTX live camera previews (:8889/cam<slot>/whep).
 * Falls back cleanly to CourtCanvas simulator when MediaMTX is not publishing.
 */
export class WhepStreamManager {
  private peers = new Map<number, RTCPeerConnection>();
  private streams = new Map<number, MediaStream>();

  async attach(slot: number, baseHost?: string): Promise<MediaStream | null> {
    if (this.streams.has(slot)) return this.streams.get(slot) ?? null;

    const host = baseHost || (typeof window !== "undefined" ? window.location.hostname : "127.0.0.1") || "127.0.0.1";
    const whepUrl = `http://${host}:8889/cam${slot}/whep`;

    try {
      const pc = new RTCPeerConnection();
      pc.addTransceiver("video", { direction: "recvonly" });
      pc.addTransceiver("audio", { direction: "recvonly" });

      const streamPromise = new Promise<MediaStream | null>((resolve) => {
        const timer = setTimeout(() => resolve(null), 4000);
        pc.ontrack = (ev) => {
          if (ev.streams && ev.streams[0]) {
            clearTimeout(timer);
            this.streams.set(slot, ev.streams[0]);
            resolve(ev.streams[0]);
          }
        };
      });

      const offer = await pc.createOffer();
      await pc.setLocalDescription(offer);
      const res = await fetch(whepUrl, {
        method: "POST",
        headers: { "Content-Type": "application/sdp" },
        body: offer.sdp ?? "",
      });
      if (!res.ok) {
        pc.close();
        return null;
      }
      const answerSdp = await res.text();
      await pc.setRemoteDescription({ type: "answer", sdp: answerSdp });
      this.peers.set(slot, pc);
      return await streamPromise;
    } catch {
      return null;
    }
  }

  getStream(slot: number): MediaStream | null {
    return this.streams.get(slot) ?? null;
  }

  detachAll(): void {
    this.peers.forEach((pc) => {
      try {
        pc.close();
      } catch {
        // ignore
      }
    });
    this.peers.clear();
    this.streams.clear();
  }
}
