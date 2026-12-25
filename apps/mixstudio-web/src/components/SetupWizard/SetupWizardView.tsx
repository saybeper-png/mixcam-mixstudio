import { useState } from "react";
import type { CameraSlotState } from "../../types/studio";

interface SetupWizardViewProps {
  cams: CameraSlotState[];
  token: string;
  apiBase: string;
  onShowToast: (title: string, sub: string) => void;
}

export function SetupWizardView({ cams, token, apiBase, onShowToast }: SetupWizardViewProps) {
  const [role, setRole] = useState("camera");
  const [slot, setSlot] = useState(2);
  const [ttl, setTtl] = useState(14400);
  const [inviteOut, setInviteOut] = useState(
    "Введите токен администратора/режиссёра и нажмите «Создать JWT-инвайт». Сгенерированный URL подходит для MixCam и OBS Browser Source (/scoreboard?token=...)."
  );

  async function createInvite() {
    if (!token) {
      setInviteOut("Сначала укажите токен администратора/режиссёра в «Токен / WS».");
      return;
    }
    try {
      const res = await fetch(`${apiBase}/api/auth/invite`, {
        method: "POST",
        headers: {
          Authorization: `Bearer ${token}`,
          "Content-Type": "application/json",
        },
        body: JSON.stringify({ role, slot, ttl_sec: ttl }),
      });
      const data = await res.json();
      setInviteOut(JSON.stringify(data, null, 2));
    } catch (err) {
      setInviteOut(`Ошибка запроса: ${String(err)}`);
    }
  }

  return (
    <div className="grid-2">
      <div className="card">
        <div className="card-title">
          <span>10-секундный мастер готовности (по реальной телеметрии)</span>
          <button
            className="btn-sm on"
            onClick={() => onShowToast("✓ МАСТЕР 10 С", "Проверьте зелёный статус всех 4 слотов")}
          >
            Проверить все камеры
          </button>
        </div>
        <table className="diag">
          <thead>
            <tr>
              <th>Слот</th>
              <th>Источник</th>
              <th>Батарея (&gt;80%)</th>
              <th>T° (&lt;38°C)</th>
              <th>RTT / NTP (&lt;16.7 мс)</th>
              <th>Статус</th>
            </tr>
          </thead>
          <tbody>
            {cams.map((c) => {
              const ok = !c.offline && c.bat >= 80 && c.temp < 38 && c.ntp <= 16.7;
              return (
                <tr key={c.id}>
                  <td>{c.label}</td>
                  <td>{c.real ? "REAL (WS)" : "SIM"}</td>
                  <td>{c.bat.toFixed(0)}%</td>
                  <td>{c.temp.toFixed(1)}°C</td>
                  <td>
                    {c.rtt.toFixed(0)} мс / {c.ntp.toFixed(1)} мс
                  </td>
                  <td style={{ color: ok ? "#4ade80" : "#fbbf24" }}>{ok ? "ГОТОВА" : "ВНИМАНИЕ"}</td>
                </tr>
              );
            })}
          </tbody>
        </table>
        <div style={{ marginTop: 8, fontSize: 11, color: "var(--muted)" }}>
          Пороги из Stage 0 (стр. 6 и 8): 1080p60 CFR, авиарежим + Wi-Fi 6 (5 ГГц), AE/AWB/AF lock, OLED Tally Lock-Mode.
        </div>
      </div>

      <div className="card">
        <div className="card-title">
          <span>Генератор JWT-инвайтов (RBAC / QR-payload)</span>
        </div>
        <div style={{ display: "flex", gap: 8, flexWrap: "wrap", marginBottom: 8 }}>
          <select className="field-select" value={role} onChange={(e) => setRole(e.target.value)}>
            <option value="camera">camera (слот)</option>
            <option value="viewer">viewer (OBS /scoreboard)</option>
            <option value="coach">coach (метки событий)</option>
            <option value="director">director (пульт)</option>
          </select>
          <input
            className="field-input"
            type="number"
            min={1}
            max={9}
            value={slot}
            onChange={(e) => setSlot(Number(e.target.value) || 1)}
            style={{ width: 65 }}
          />
          <input
            className="field-input"
            type="number"
            min={60}
            max={86400}
            value={ttl}
            onChange={(e) => setTtl(Number(e.target.value) || 14400)}
            style={{ width: 90 }}
          />
          <button className="btn-sm on" onClick={createInvite}>
            Создать JWT-инвайт
          </button>
        </div>
        <div className="code-box">{inviteOut}</div>
      </div>
    </div>
  );
}
