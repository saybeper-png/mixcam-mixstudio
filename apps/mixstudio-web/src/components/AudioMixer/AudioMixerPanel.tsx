import { useEffect, useRef, useState } from "react";
import { StreamAudioMeter } from "../../services/audioMeter";
import type { MixerChannel } from "../../types/studio";

interface AudioMixerPanelProps {
  channels: MixerChannel[];
  pgmSlot: number;
  afv2: boolean;
  ducking: boolean;
  whepStreams?: Record<number, MediaStream | null>;
  onGainChange: (id: string, gain: number) => void;
  onToggleMute: (id: string) => void;
  onDelayChange: (id: string, delayMs: number) => void;
  onToggleAfv2: () => void;
  onToggleDucking: () => void;
}

function slotForRole(role: MixerChannel["role"]): number | null {
  if (role === "cam1") return 1;
  if (role === "cam2") return 2;
  if (role === "cam3") return 3;
  if (role === "comm") return 4;
  return null;
}

export function AudioMixerPanel({
  channels,
  pgmSlot,
  afv2,
  ducking,
  whepStreams,
  onGainChange,
  onToggleMute,
  onDelayChange,
  onToggleAfv2,
  onToggleDucking,
}: AudioMixerPanelProps) {
  const [levels, setLevels] = useState<Record<string, number>>({});
  const [limiterOn, setLimiterOn] = useState(true);
  const [gateOn, setGateOn] = useState(true);
  const [eqLow, setEqLow] = useState(0);
  const [eqMid, setEqMid] = useState(0);
  const [eqHigh, setEqHigh] = useState(0);
  const [eqTargetId, setEqTargetId] = useState<string>("master");
  const [channelEq, setChannelEq] = useState<Record<string, { low: number; mid: number; high: number }>>({});
  const [channelBuses, setChannelBuses] = useState<Record<string, { M: boolean; A: boolean; B: boolean }>>({});
  const [audioOutputs, setAudioOutputs] = useState<MediaDeviceInfo[]>([]);
  const [selectedSinkId, setSelectedSinkId] = useState<string>("");
  const metersRef = useRef<Record<string, StreamAudioMeter>>({});

  useEffect(() => {
    const loadDevices = async () => {
      if (!navigator.mediaDevices?.enumerateDevices) return;
      try {
        const list = await navigator.mediaDevices.enumerateDevices();
        setAudioOutputs(list.filter((d) => d.kind === "audiooutput"));
      } catch {
        // ignore permissions error
      }
    };
    loadDevices();
  }, []);

  useEffect(() => {
    if (!selectedSinkId) return;
    Object.values(metersRef.current).forEach((m) => {
      m.setOutputDevice(selectedSinkId).catch(() => {});
    });
  }, [selectedSinkId]);

  useEffect(() => {
    for (const ch of channels) {
      const slot = slotForRole(ch.role);
      if (slot == null) continue;
      if (!metersRef.current[ch.id]) {
        metersRef.current[ch.id] = new StreamAudioMeter();
      }
      metersRef.current[ch.id].setLimiter(limiterOn);
      const chEq = channelEq[ch.id] ?? { low: eqLow, mid: eqMid, high: eqHigh };
      metersRef.current[ch.id].setEq(chEq.low, chEq.mid, chEq.high);
      metersRef.current[ch.id].attach(whepStreams?.[slot] ?? null);
    }
  }, [channels, whepStreams, limiterOn, eqLow, eqMid, eqHigh, channelEq]);

  useEffect(() => {
    return () => {
      Object.values(metersRef.current).forEach((m) => m.detach());
      metersRef.current = {};
    };
  }, []);

  const hasLiveAudio = Object.values(whepStreams ?? {}).some((s) => Boolean(s && s.getAudioTracks().length > 0));

  useEffect(() => {
    const id = window.setInterval(() => {
      if (document.hidden) return;
      const next: Record<string, number> = {};
      let masterSum = 0;
      let activeCount = 0;
      for (const ch of channels) {
        if (ch.role === "master") continue;
        if (ch.mute) {
          next[ch.id] = 0;
          continue;
        }
        const rawOrig = metersRef.current[ch.id]?.readLevelPct() ?? 0;
        const raw = gateOn && rawOrig < 12 ? 0 : rawOrig;
        let scaled = raw * (ch.gain / 80);
        if (ch.role !== "comm") {
          if (afv2 && !ch.role.endsWith(String(pgmSlot))) scaled *= 0.42;
          if (ducking) scaled *= 0.35;
        }
        const lvl = Math.min(100, Math.round(scaled));
        next[ch.id] = lvl;
        if (raw > 0) activeCount += 1;
        masterSum += lvl;
      }
      const master = channels.find((c) => c.role === "master");
      if (master) {
        next[master.id] = master.mute
          ? 0
          : Math.min(100, Math.round((masterSum / Math.max(1, activeCount || 4)) * (master.gain / 85)));
      }
      setLevels(next);
    }, 120);
    return () => window.clearInterval(id);
  }, [channels, pgmSlot, afv2, ducking, gateOn]);

  return (
    <section className="card">
      <div className="card-title">
        <span>Аудиомикшер (Web Audio DSP / AFV2 / задержка мс)</span>
        <div style={{ display: "flex", gap: 6, alignItems: "center", flexWrap: "wrap" }}>
          <span style={{ fontSize: 9.5, color: hasLiveAudio ? "#4ade80" : "#94a3b8" }}>
            {hasLiveAudio ? "● Web Audio DSP: LIVE" : "Ожидание WHEP-аудио"}
          </span>
          <button className={`btn-sm ${limiterOn ? "on" : ""}`} onClick={() => setLimiterOn((v) => !v)}>
            Limiter -3dB: {limiterOn ? "ВКЛ" : "ВЫКЛ"}
          </button>
          <button className={`btn-sm ${gateOn ? "on" : ""}`} onClick={() => setGateOn((v) => !v)}>
            Gate -40dB: {gateOn ? "ВКЛ" : "ВЫКЛ"}
          </button>
          {audioOutputs.length > 0 && (
            <select
              className="field-select"
              style={{ fontSize: 10, padding: "2px 6px", maxWidth: 160 }}
              value={selectedSinkId}
              onChange={(e) => setSelectedSinkId(e.target.value)}
              title="Выбор наушников / аудиовыхода для PFL прослушки"
            >
              <option value="">🎧 Вывод: По умолч.</option>
              {audioOutputs.map((d, idx) => (
                <option key={d.deviceId || idx} value={d.deviceId}>
                  {d.label || `Наушники ${idx + 1}`}
                </option>
              ))}
            </select>
          )}
          <button className={`btn-sm ${afv2 ? "on" : ""}`} onClick={onToggleAfv2}>
            AFV2: {afv2 ? "ВКЛ" : "ВЫКЛ"}
          </button>
          <button className={`btn-sm ${ducking ? "on" : ""}`} onClick={onToggleDucking}>
            {ducking ? "🎙 Дакинг −12 dB" : "🎙 Дакинг"}
          </button>
        </div>
      </div>
      <div style={{ display: "flex", gap: 10, alignItems: "center", flexWrap: "wrap", padding: "6px 10px", marginBottom: 8, background: "#0b1120", border: "1px solid var(--border)", borderRadius: 6, fontSize: 10 }}>
        <strong style={{ color: "#93c5fd" }}>Поканальный EQ:</strong>
        <select
          className="field-select"
          style={{ fontSize: 10, padding: "2px 6px" }}
          value={eqTargetId}
          onChange={(e) => setEqTargetId(e.target.value)}
        >
          <option value="master">Все каналы (Master)</option>
          {channels.filter((c) => c.role !== "master").map((c) => (
            <option key={c.id} value={c.id}>{c.name}</option>
          ))}
        </select>
        {(() => {
          const cur = eqTargetId === "master"
            ? { low: eqLow, mid: eqMid, high: eqHigh }
            : (channelEq[eqTargetId] ?? { low: eqLow, mid: eqMid, high: eqHigh });
          const updateEq = (band: "low" | "mid" | "high", val: number) => {
            if (eqTargetId === "master") {
              if (band === "low") setEqLow(val);
              if (band === "mid") setEqMid(val);
              if (band === "high") setEqHigh(val);
            } else {
              setChannelEq((prev) => ({
                ...prev,
                [eqTargetId]: { ...cur, [band]: val },
              }));
            }
          };
          return (
            <>
              <label style={{ display: "flex", alignItems: "center", gap: 4 }}>
                <span>Bass {cur.low > 0 ? `+${cur.low}` : cur.low}dB</span>
                <input type="range" min={-12} max={12} value={cur.low} onChange={(e) => updateEq("low", Number(e.target.value))} style={{ width: 64 }} />
              </label>
              <label style={{ display: "flex", alignItems: "center", gap: 4 }}>
                <span>Mid {cur.mid > 0 ? `+${cur.mid}` : cur.mid}dB</span>
                <input type="range" min={-12} max={12} value={cur.mid} onChange={(e) => updateEq("mid", Number(e.target.value))} style={{ width: 64 }} />
              </label>
              <label style={{ display: "flex", alignItems: "center", gap: 4 }}>
                <span>High {cur.high > 0 ? `+${cur.high}` : cur.high}dB</span>
                <input type="range" min={-12} max={12} value={cur.high} onChange={(e) => updateEq("high", Number(e.target.value))} style={{ width: 64 }} />
              </label>
              {(cur.low !== 0 || cur.mid !== 0 || cur.high !== 0) && (
                <button
                  className="btn-sm"
                  style={{ fontSize: 9.5, padding: "1px 6px" }}
                  onClick={() => {
                    if (eqTargetId === "master") {
                      setEqLow(0); setEqMid(0); setEqHigh(0);
                    } else {
                      setChannelEq((prev) => ({ ...prev, [eqTargetId]: { low: 0, mid: 0, high: 0 } }));
                    }
                  }}
                >
                  ↺ 0 dB
                </button>
              )}
            </>
          );
        })()}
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
            {ch.role !== "master" && (
              <div style={{ display: "flex", gap: 2, marginTop: 4, justifyContent: "center" }}>
                {(["M", "A", "B"] as const).map((bus) => {
                  const buses = channelBuses[ch.id] ?? { M: true, A: false, B: false };
                  const active = buses[bus];
                  return (
                    <button
                      key={bus}
                      className="btn-sm"
                      style={{
                        flex: 1,
                        padding: "1px 0",
                        fontSize: 9,
                        background: active ? (bus === "M" ? "#dc2626" : bus === "A" ? "#0284c7" : "#15803d") : "#0f172a",
                        borderColor: active ? "#fff" : "#334155",
                        color: active ? "#fff" : "#94a3b8",
                      }}
                      onClick={() =>
                        setChannelBuses((prev) => ({
                          ...prev,
                          [ch.id]: { ...buses, [bus]: !active },
                        }))
                      }
                      title={bus === "M" ? "Bus M (Master)" : bus === "A" ? "Bus A (Aux / Запись)" : "Bus B (Наушники / IFB)"}
                    >
                      {bus}
                    </button>
                  );
                })}
              </div>
            )}
          </div>
        ))}
      </div>
    </section>
  );
}
