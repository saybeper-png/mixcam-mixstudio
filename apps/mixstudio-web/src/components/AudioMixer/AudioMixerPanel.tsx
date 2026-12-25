import { useEffect, useState } from "react";
import type { MixerChannel } from "../../types/studio";

interface AudioMixerPanelProps {
  channels: MixerChannel[];
  pgmSlot: number;
  afv2: boolean;
  ducking: boolean;
  onGainChange: (id: string, gain: number) => void;
  onToggleMute: (id: string) => void;
  onDelayChange: (id: string, delayMs: number) => void;
  onToggleAfv2: () => void;
  onToggleDucking: () => void;
}

export function AudioMixerPanel({
  channels,
  pgmSlot,
  afv2,
  ducking,
  onGainChange,
  onToggleMute,
  onDelayChange,
  onToggleAfv2,
  onToggleDucking,
}: AudioMixerPanelProps) {
  const [levels, setLevels] = useState<Record<string, number>>({});

  useEffect(() => {
    const id = window.setInterval(() => {
      if (document.hidden) return;
      const t = performance.now() / 1000;
      const next: Record<string, number> = {};
      let masterSum = 0;
      for (const ch of channels) {
        if (ch.role === "master") continue;
        if (ch.mute) {
          next[ch.id] = 0;
          continue;
        }
        let base =
          ch.role === "comm"
            ? ducking
              ? 68 + Math.random() * 20
              : 18 + Math.random() * 14
            : 28 + 26 * Math.abs(Math.sin(t * 3.4 + ch.name.length));
        if (ch.role !== "comm") {
          if (afv2 && !ch.role.endsWith(String(pgmSlot))) base *= 0.42;
          if (ducking) base *= 0.35;
        }
        const lvl = Math.min(100, base * (ch.gain / 80));
        next[ch.id] = lvl;
        masterSum += lvl;
      }
      const master = channels.find((c) => c.role === "master");
      if (master) {
        next[master.id] = master.mute ? 0 : Math.min(100, (masterSum / 4) * (master.gain / 85));
      }
      setLevels(next);
    }, 140);
    return () => window.clearInterval(id);
  }, [channels, pgmSlot, afv2, ducking]);

  return (
    <section className="card">
      <div className="card-title">
        <span>Аудиомикшер (UI-превью DSP / AFV2 / задержка мс)</span>
        <div style={{ display: "flex", gap: 6, alignItems: "center" }}>
          <span style={{ fontSize: 9.5, color: "#fde68a" }}>Демо-уровни (Web Audio DSP — Этап 2)</span>
          <button className={`btn-sm ${afv2 ? "on" : ""}`} onClick={onToggleAfv2}>
            AFV2: {afv2 ? "ВКЛ" : "ВЫКЛ"}
          </button>
          <button className={`btn-sm ${ducking ? "on" : ""}`} onClick={onToggleDucking}>
            {ducking ? "🎙 Дакинг −12 dB" : "🎙 Дакинг"}
          </button>
        </div>
      </div>
      <div className="mixer-grid">
        {channels.map((ch) => (
          <div key={ch.id} className={`ch ${ch.role === "master" ? "master" : ""}`}>
            <div className="ch-name">{ch.name}</div>
            <div className="meter">
              <div className="meter-fill" style={{ height: `${levels[ch.id] ?? 0}%` }} />
            </div>
            <input
              type="range"
              min={0}
              max={100}
              value={ch.gain}
              onChange={(e) => onGainChange(ch.id, Number(e.target.value))}
            />
            <div className="ch-db">{Math.round((ch.gain - 80) * 0.5)} dB</div>
            <div style={{ display: "flex", alignItems: "center", gap: 4 }}>
              <span className="ch-db">delay</span>
              <input
                type="number"
                min={0}
                max={2000}
                value={ch.delayMs}
                onChange={(e) => onDelayChange(ch.id, Math.max(0, Number(e.target.value) || 0))}
                style={{ width: 48, background: "#0b1120", border: "1px solid var(--border)", color: "#fff", borderRadius: 4, fontSize: 10, padding: "1px 4px" }}
              />
              <span className="ch-db">мс</span>
            </div>
            <button
              className={`btn-sm ${ch.mute ? "muted" : ""}`}
              style={{ width: "100%" }}
              onClick={() => onToggleMute(ch.id)}
            >
              {ch.mute ? "MUTE" : "ON"}
            </button>
          </div>
        ))}
      </div>
    </section>
  );
}
