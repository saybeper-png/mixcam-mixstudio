import type { ScoreUpdatePayload } from "../../types/studio";

interface OcrConfirmViewProps {
  pendingOcr: ScoreUpdatePayload | null;
  homeName: string;
  awayName: string;
  onSimulateLowConf: () => void;
  onConfirm: (p: ScoreUpdatePayload) => void;
  onReject: () => void;
}

export function OcrConfirmView({
  pendingOcr,
  homeName,
  awayName,
  onSimulateLowConf,
  onConfirm,
  onReject,
}: OcrConfirmViewProps) {
  return (
    <div className="card">
      <div className="card-title">
        <span>Подтверждение OCR-табло (порог авто-публикации: ≥90%, fallback: &lt;85%)</span>
        <button className="btn-sm" onClick={onSimulateLowConf}>
          Симулировать OCR (conf 78%)
        </button>
      </div>
      <div style={{ padding: 12, background: "var(--panel-2)", border: "1px solid var(--border)", borderRadius: 7 }}>
        {!pendingOcr ? (
          <div style={{ fontSize: 12 }}>
            Ожидающих подтверждения OCR-обновлений нет. При получении <code>score.update</code> с{" "}
            <code>source=&quot;ocr&quot;</code> и <code>conf &lt; 0.90</code> сервер НЕ меняет эфирное табло, а
            отправляет запрос сюда.
          </div>
        ) : (
          <div>
            <div style={{ fontWeight: 800, color: "#fde68a" }}>
              ⚠ Требуется подтверждение оператора · Уверенность OCR: {Math.round((pendingOcr.conf ?? 0) * 100)}%
            </div>
            <div style={{ fontSize: 22, fontWeight: 900, margin: "8px 0" }}>
              {pendingOcr.home_name || homeName} {pendingOcr.home} : {pendingOcr.away} {pendingOcr.away_name || awayName} ·{" "}
              {pendingOcr.clock || "00:00"}
            </div>
            <button className="btn-sm on" onClick={() => onConfirm(pendingOcr)}>
              Подтвердить и опубликовать
            </button>
            <button className="btn-sm muted" style={{ marginLeft: 8 }} onClick={onReject}>
              Отклонить
            </button>
          </div>
        )}
      </div>
    </div>
  );
}
