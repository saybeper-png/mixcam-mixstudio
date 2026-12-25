import { useCallback, useEffect, useRef, useState } from "react";
import type { CameraSlotState, SidelinePoint } from "../../types/studio";
import { drawCamFrame } from "../CourtCanvas";

interface SidelineAndConsentViewProps {
  cam: CameraSlotState;
  matchId: string;
  token: string;
  apiBase: string;
  onConsentSummaryChange: (verified: boolean, active: number, total: number) => void;
  onShowToast: (title: string, sub: string) => void;
}

const DEFAULT_PTS: SidelinePoint[] = [
  { x: 0.08, y: 0.14 },
  { x: 0.92, y: 0.14 },
  { x: 0.92, y: 0.86 },
  { x: 0.08, y: 0.86 },
];

export function SidelineAndConsentView({
  cam,
  matchId,
  token,
  apiBase,
  onConsentSummaryChange,
  onShowToast,
}: SidelineAndConsentViewProps) {
  const [pts, setPts] = useState<SidelinePoint[]>(DEFAULT_PTS);
  const dragIdxRef = useRef(-1);
  const canvasRef = useRef<HTMLCanvasElement | null>(null);

  const [code, setCode] = useState("");
  const [team, setTeam] = useState("");
  const [jersey, setJersey] = useState("");
  const [allowClosed, setAllowClosed] = useState(true);
  const [allowArchive, setAllowArchive] = useState(true);
  const [allowCoach, setAllowCoach] = useState(true);
  const [allowPublic, setAllowPublic] = useState(false);
  const [refused, setRefused] = useState(false);
  const [summaryText, setSummaryText] = useState("Подключитесь с токеном admin/director для управления реестром согласий.");
  const [listText, setListText] = useState("Записи согласий (только код реестра и флаги допуска). Обучение стороннего ИИ строго ЗАПРЕЩЕНО.");

  useEffect(() => {
    const cv = canvasRef.current;
    if (!cv) return;
    const ctx = cv.getContext("2d");
    if (!ctx) return;
    drawCamFrame(ctx, cv.width, cv.height, cam, 1.5, false, false);
    ctx.fillStyle = "rgba(56,189,248,0.18)";
    ctx.strokeStyle = "#38bdf8";
    ctx.lineWidth = 3;
    ctx.beginPath();
    pts.forEach((p, i) => {
      const x = p.x * cv.width;
      const y = p.y * cv.height;
      if (i === 0) ctx.moveTo(x, y);
      else ctx.lineTo(x, y);
    });
    ctx.closePath();
    ctx.fill();
    ctx.stroke();
    pts.forEach((p, i) => {
      ctx.fillStyle = "#f97316";
      ctx.beginPath();
      ctx.arc(p.x * cv.width, p.y * cv.height, 9, 0, Math.PI * 2);
      ctx.fill();
      ctx.fillStyle = "#fff";
      ctx.font = "bold 10px sans-serif";
      ctx.fillText(String(i + 1), p.x * cv.width - 3, p.y * cv.height + 3);
    });
  }, [cam, pts]);

  const presetJson = JSON.stringify(
    {
      name: "Спортзал Арена",
      field_m: "42x22",
      points: pts.map((p) => ({ x: Number(p.x.toFixed(3)), y: Number(p.y.toFixed(3)) })),
    },
    null,
    2
  );

  const refreshConsents = useCallback(async () => {
    if (!token) return;
    try {
      const res = await fetch(`${apiBase}/api/consents?match_id=${encodeURIComponent(matchId)}`, {
        headers: { Authorization: `Bearer ${token}` },
      });
      if (!res.ok) return;
      const data = await res.json();
      const s = data.summary || {};
      onConsentSummaryChange(Boolean(s.verified_closed_stream), s.active || 0, s.total || 0);
      setSummaryText(
        `Матч ${s.match_id}: активных ${s.active}/${s.total}, отказов ${s.refused}, отозвано ${s.revoked}, публичный экспорт ${s.public_export_allowed ? "РАЗРЕШЁН" : "ЗАБЛОКИРОВАН"}`
      );
      setListText(JSON.stringify(data.items, null, 2));
    } catch {
      // ignore
    }
  }, [apiBase, matchId, onConsentSummaryChange, token]);

  useEffect(() => {
    refreshConsents();
  }, [refreshConsents]);

  async function savePreset() {
    if (!token) {
      onShowToast("НУЖЕН ТОКЕН", "Сохранение пресета требует авторизации");
      return;
    }
    const res = await fetch(`${apiBase}/api/venue/preset`, {
      method: "PUT",
      headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json" },
      body: presetJson,
    });
    onShowToast(res.ok ? "✓ ПРЕСЕТ СОХРАНЁН" : "⚠ ОШИБКА", `HTTP ${res.status}`);
  }

  async function addConsent() {
    if (!code.trim() || !token) {
      onShowToast("НУЖЕН КОД И ТОКЕН", "Заполните код записи");
      return;
    }
    const res = await fetch(`${apiBase}/api/consents`, {
      method: "POST",
      headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json" },
      body: JSON.stringify({
        record_code: code.trim(),
        match_id: matchId,
        team_name: team.trim(),
        jersey_no: jersey.trim(),
        allow_closed_stream: allowClosed,
        allow_archive: allowArchive,
        allow_coach_analysis: allowCoach,
        allow_public_clips: allowPublic,
        allow_ai_training: false,
        refused,
      }),
    });
    if (res.ok) {
      setCode("");
      refreshConsents();
    } else {
      onShowToast("⚠ ОШИБКА СОГЛАСИЯ", `HTTP ${res.status}`);
    }
  }

  async function testPublicExport() {
    if (!token) return;
    const res = await fetch(`${apiBase}/api/match/${encodeURIComponent(matchId)}/export?public=true`, {
      headers: { Authorization: `Bearer ${token}` },
    });
    const txt = await res.text();
    setListText(`HTTP ${res.status}\n${txt}`);
  }

  return (
    <div className="grid-2">
      <div className="card">
        <div className="card-title">
          <span>Виртуальная боковая линия (4 точки, пресет зала JSON)</span>
          <div style={{ display: "flex", gap: 5 }}>
            <button className="btn-sm" onClick={() => setPts(DEFAULT_PTS)}>
              Сбросить
            </button>
            <button className="btn-sm on" onClick={savePreset}>
              Сохранить пресет
            </button>
          </div>
        </div>
        <div className="sideline-wrap">
          <canvas
            ref={canvasRef}
            width={640}
            height={360}
            onPointerDown={(ev) => {
              const rect = ev.currentTarget.getBoundingClientRect();
              const px = (ev.clientX - rect.left) / rect.width;
              const py = (ev.clientY - rect.top) / rect.height;
              let best = -1;
              let minD = 0.08;
              pts.forEach((p, i) => {
                const d = Math.hypot(p.x - px, p.y - py);
                if (d < minD) {
                  minD = d;
                  best = i;
                }
              });
              dragIdxRef.current = best;
            }}
            onPointerMove={(ev) => {
              if (dragIdxRef.current < 0) return;
              const rect = ev.currentTarget.getBoundingClientRect();
              const nx = Math.max(0.02, Math.min(0.98, (ev.clientX - rect.left) / rect.width));
              const ny = Math.max(0.02, Math.min(0.98, (ev.clientY - rect.top) / rect.height));
              setPts((prev) => prev.map((p, i) => (i === dragIdxRef.current ? { x: nx, y: ny } : p)));
            }}
            onPointerUp={() => {
              dragIdxRef.current = -1;
            }}
          />
        </div>
        <div style={{ marginTop: 6, fontSize: 10.5, color: "var(--muted)" }}>
          Перетаскивайте 4 угловые точки площадки (42×22 м / 40×20 м). Модуль CV-автообрезки и DockKit подключаются на Этапе 2 (v1.1–v1.2).
        </div>
        <div className="code-box" style={{ marginTop: 6, maxHeight: 95 }}>
          {presetJson}
        </div>
      </div>

      <div className="card">
        <div className="card-title">
          <span>Реестр согласий родителей (GDPR / 152-ФЗ / COPPA)</span>
          <button className="btn-sm" onClick={refreshConsents}>
            Обновить
          </button>
        </div>
        <div style={{ fontSize: 11, marginBottom: 8, color: "#fde68a" }}>{summaryText}</div>
        <div style={{ display: "flex", gap: 6, flexWrap: "wrap", marginBottom: 6 }}>
          <input className="field-input" value={code} onChange={(e) => setCode(e.target.value)} placeholder="Код (напр. P-07)" style={{ width: 130 }} />
          <input className="field-input" value={team} onChange={(e) => setTeam(e.target.value)} placeholder="Команда" style={{ width: 110 }} />
          <input className="field-input" value={jersey} onChange={(e) => setJersey(e.target.value)} placeholder="№" style={{ width: 52 }} />
        </div>
        <div style={{ display: "flex", gap: 10, flexWrap: "wrap", fontSize: 11, marginBottom: 8 }}>
          <label><input type="checkbox" checked={allowClosed} onChange={(e) => setAllowClosed(e.target.checked)} /> Закрытый стрим</label>
          <label><input type="checkbox" checked={allowArchive} onChange={(e) => setAllowArchive(e.target.checked)} /> Архив</label>
          <label><input type="checkbox" checked={allowCoach} onChange={(e) => setAllowCoach(e.target.checked)} /> Тренер</label>
          <label><input type="checkbox" checked={allowPublic} onChange={(e) => setAllowPublic(e.target.checked)} /> Публичные клипы</label>
          <label><input type="checkbox" checked={refused} onChange={(e) => setRefused(e.target.checked)} /> Отказ от съёмки</label>
        </div>
        <div style={{ display: "flex", gap: 6, flexWrap: "wrap", marginBottom: 8 }}>
          <button className="btn-sm on" onClick={addConsent}>
            Сохранить запись
          </button>
          <button className="btn-sm" onClick={testPublicExport}>
            Проверить публичный экспорт
          </button>
        </div>
        <div className="code-box" style={{ maxHeight: 145 }}>
          {listText}
        </div>
      </div>
    </div>
  );
}
