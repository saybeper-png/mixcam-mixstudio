/**
 * WebMIDI controller bridge for MixStudio (supports USB MIDI pads & faders in Chrome/Edge).
 * Note On 36..39 (C1..D#1) or 0..3 -> PVW CAM 1..4
 * Note On 40/48 -> CUT, 41/49 -> MIX, 42/50 -> GOAL REPLAY, 43/51 -> REC toggle
 * CC 1..4 -> Audio Mixer channels 1..4 gain (0..100)
 */

export interface WebMidiHandlers {
  onSelectPvw: (slot: number) => void;
  onTransition: (mode: "CUT" | "MIX") => void;
  onGoalReplay: () => void;
  onToggleRec: () => void;
  onMixerGain: (channelIndex: number, gain: number) => void;
  onDeviceStatus?: (deviceNames: string[]) => void;
}

export function attachWebMidi(handlers: WebMidiHandlers): () => void {
  if (typeof navigator.requestMIDIAccess !== "function") {
    return () => {};
  }

  let disposed = false;
  let accessRef: MIDIAccess | null = null;

  const bindInputs = () => {
    if (!accessRef || disposed) return;
    const names: string[] = [];
    accessRef.inputs.forEach((input) => {
      if (input.name) names.push(input.name);
      input.onmidimessage = (ev) => {
        if (!ev.data || ev.data.length < 3) return;
        const [status, data1, data2] = ev.data;
        const cmd = status & 0xf0;
        if (cmd === 0x90 && data2 > 0) {
          if (data1 >= 36 && data1 <= 39) handlers.onSelectPvw(data1 - 35);
          else if (data1 >= 0 && data1 <= 3) handlers.onSelectPvw(data1 + 1);
          else if (data1 === 40 || data1 === 48) handlers.onTransition("CUT");
          else if (data1 === 41 || data1 === 49) handlers.onTransition("MIX");
          else if (data1 === 42 || data1 === 50) handlers.onGoalReplay();
          else if (data1 === 43 || data1 === 51) handlers.onToggleRec();
        } else if (cmd === 0xb0 && data1 >= 1 && data1 <= 4) {
          handlers.onMixerGain(data1 - 1, Math.round((data2 / 127) * 100));
        }
      };
    });
    handlers.onDeviceStatus?.(names);
  };

  navigator
    .requestMIDIAccess()
    .then((access) => {
      if (disposed) return;
      accessRef = access;
      bindInputs();
      access.onstatechange = bindInputs;
    })
    .catch(() => {
      // Permission denied or unsupported environment
    });

  return () => {
    disposed = true;
    if (accessRef) {
      accessRef.onstatechange = null;
      accessRef.inputs.forEach((input) => {
        input.onmidimessage = null;
      });
    }
  };
}
