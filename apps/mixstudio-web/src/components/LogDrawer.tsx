import type { WsLogEntry } from "../types/studio";

interface LogDrawerProps {
  entries: WsLogEntry[];
  onClear: () => void;
  onCopyLast: () => void;
}

export function LogDrawer({ entries, onClear, onCopyLast }: LogDrawerProps) {
  return (
    <aside className="log-panel">
      <div className="log-head">
        <div>
          <div className="log-title">Журнал WebSocket-событий</div>
          <div className="log-sub">MixCam Control v0.1</div>
        </div>
        <div style={{ display: "flex", gap: 4 }}>
          <button className="btn-sm" onClick={onCopyLast}>
            Копия
          </button>
          <button className="btn-sm" onClick={onClear}>
            Очистить
          </button>
        </div>
      </div>
      <div className="log-body">
        {entries.map((e, idx) => (
          <div key={`${e.time}-${idx}`} className={`log-item ${e.cls}`}>
            <div className="log-meta">
              <span>{e.type}</span>
              <span style={{ color: "#64748b" }}>{e.time}</span>
            </div>
            <div>{e.json}</div>
          </div>
        ))}
      </div>
      <div className="log-foot">
        <span>Событий: {entries.length}</span>
        <span style={{ color: "#4ade80" }}>● Draft 2020-12</span>
      </div>
    </aside>
  );
}
