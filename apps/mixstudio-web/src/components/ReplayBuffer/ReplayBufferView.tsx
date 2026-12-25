import { useCallback, useEffect, useState } from "react";
import type { ClipItem } from "../../types/studio";

interface ReplayBufferViewProps {
  token: string;
  apiBase: string;
  pgmSlot: number;
  replayStatusText: string;
  onTriggerReplay: (slot: number, windowSec: number, aspect: "16:9" | "9:16", tag: "GOAL" | "SAVE" | "FOUL" | "TIMEOUT" | "HIGHLIGHT") => void;
}

export function ReplayBufferView({ token, apiBase, pgmSlot, replayStatusText, onTriggerReplay }: ReplayBufferViewProps) {
  const [clips, setClips] = useState<ClipItem[]>([]);
  const [selectedUrl, setSelectedUrl] = useState<string | null>(null);
  const [windowSec, setWindowSec] = useState(12);
  const [aspect, setAspect] = useState<"16:9" | "9:16">("16:9");

  const refreshClips = useCallback(async () => {
    if (!token) return;
    try {
      const res = await fetch(`${apiBase}/api/clips`, {
        headers: { Authorization: `Bearer ${token}` },
      });
      if (!res.ok) return;
      const data = await res.json();
      setClips(data.clips ?? []);
    } catch {
      // ignore
    }
  }, [apiBase, token]);

  useEffect(() => {
    refreshClips();
  }, [refreshClips]);

  return (
    <div className="grid-2">
      <div className="card">
        <div className="card-title">
          <span>Кольцевой буфер повторов (5–30 с, LGPL FFmpeg worker)</span>
        </div>
        <div style={{ display: "flex", gap: 8, flexWrap: "wrap", marginBottom: 10 }}>
          <select className="field-select" value={windowSec} onChange={(e) => setWindowSec(Number(e.target.value))}>
            <option value={5}>5 сек</option>
            <option value={10}>10 сек</option>
            <option value={12}>12 сек</option>
            <option value={20}>20 сек</option>
            <option value={30}>30 сек</option>
          </select>
          <select className="field-select" value={aspect} onChange={(e) => setAspect(e.target.value as "16:9" | "9:16")}>
            <option value="16:9">16:9 (YouTube/VK)</option>
            <option value="9:16">9:16 (Shorts/Клипы)</option>
          </select>
          <button className="btn-sm on" onClick={() => onTriggerReplay(pgmSlot, windowSec, aspect, "HIGHLIGHT")}>
            Вырезать повтор (КАМ {pgmSlot})
          </button>
          <button className="btn-sm" onClick={refreshClips}>
            Обновить список
          </button>
        </div>
        <div style={{ fontSize: 11, color: "var(--muted)", marginBottom: 8 }}>{replayStatusText}</div>
        <div className="code-box" style={{ maxHeight: 210 }}>
          {clips.length === 0
            ? "Готовых .mp4 клипов в data/exports пока нет (запустите Docker с профилем `--profile replay` и сегментами MediaMTX)."
            : clips.map((c) => (
                <div
                  key={c.name}
                  style={{ display: "flex", justifyContent: "space-between", alignItems: "center", padding: "4px 0", borderBottom: "1px solid #1e293b" }}
                >
                  <span>
                    {c.name} ({Math.round(c.size_bytes / 1024)} KB)
                  </span>
                  <button
                    className="btn-sm on"
                    onClick={() => setSelectedUrl(`${apiBase}${c.url}?token=${encodeURIComponent(token)}`)}
                  >
                    Смотреть
                  </button>
                </div>
              ))}
        </div>
      </div>

      <div className="card">
        <div className="card-title">
          <span>Предпросмотр клипа</span>
        </div>
        {selectedUrl ? (
          <video src={selectedUrl} controls style={{ width: "100%", borderRadius: 6, background: "#000" }} />
        ) : (
          <div style={{ padding: 24, textAlign: "center", color: "var(--muted)", border: "1px dashed var(--border)", borderRadius: 6 }}>
            Выберите готовый клип слева для воспроизведения.
          </div>
        )}
      </div>
    </div>
  );
}
