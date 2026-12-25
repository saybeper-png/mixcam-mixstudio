import { useState } from "react";
import type { CameraSlotState, MatchEventItem } from "../../types/studio";
import { CourtCanvas } from "../CourtCanvas";

interface SwitcherViewProps {
  cams: CameraSlotState[];
  pvwSlot: number;
  pgmSlot: number;
  oledLock: boolean;
  ducking: boolean;
  homeName: string;
  awayName: string;
  homeScore: number;
  awayScore: number;
  homeFouls: number;
  awayFouls: number;
  period: number;
  clockSec: number;
  clockRunning: boolean;
  replayStatusText: string;
  toast: { title: string; sub: string } | null;
  failoverBanner: string | null;
  events: MatchEventItem[];
  whepStreams: Record<number, MediaStream | null>;
  onSelectPvw: (slot: number) => void;
  onTransition: (mode: "CUT" | "MIX") => void;
  onToggleOledLock: () => void;
  onGoalReplay: (windowSec: number, aspect: "16:9" | "9:16", autoScore: boolean) => void;
  onAddMarker: (tag: "GOAL" | "FOUL" | "SAVE" | "TIMEOUT") => void;
  onTeamNamesChange: (home: string, away: string) => void;
  onAdjScore: (side: "home" | "away", delta: number) => void;
  onAdjFoul: (side: "home" | "away", delta: number) => void;
  onTogglePeriod: () => void;
  onToggleClock: () => void;
  onResetClock: () => void;
  onClearTimeline: () => void;
  onShowToast: (title: string, sub: string) => void;
}

function fmtClock(sec: number): string {
  const s = Math.max(0, Math.floor(sec));
  return `${String(Math.floor(s / 60)).padStart(2, "0")}:${String(s % 60).padStart(2, "0")}`;
}

export function SwitcherView(props: SwitcherViewProps) {
  const [autoScore, setAutoScore] = useState(true);
  const [replayWin, setReplayWin] = useState(12);
  const [replayAspect, setReplayAspect] = useState<"16:9" | "9:16">("16:9");

  const pvwCam = props.cams.find((c) => c.id === props.pvwSlot) ?? props.cams[0];
  const pgmCam = props.cams.find((c) => c.id === props.pgmSlot) ?? props.cams[1] ?? props.cams[0];

  return (
    <>
      <section className="monitors">
        <div className="monitor pvw">
          <div className="mon-header">
            <span>ПРЕВЬЮ (PVW) · {pvwCam.label}</span>
            <span>{pvwCam.real ? "LIVE TELEMETRY" : "1080p60 CFR · СИМУЛЯТОР"}</span>
          </div>
          <div className="mon-stage">
            <CourtCanvas
              cam={pvwCam}
              width={640}
              height={360}
              ducking={props.ducking}
              isMonitor
              stream={props.whepStreams[pvwCam.id] ?? null}
            />
          </div>
        </div>

        <div className="monitor pgm">
          <div className="mon-header">
            <span>ЭФИР (PGM) · {pgmCam.label}</span>
            <span>LIVE · 1080p60 · H.265/SRT</span>
          </div>
          <div className="mon-stage">
            <CourtCanvas
              cam={pgmCam}
              width={640}
              height={360}
              ducking={props.ducking}
              isMonitor
              stream={props.whepStreams[pgmCam.id] ?? null}
            />

            <div className="scorebug">
              <div className="sb-live">LIVE</div>
              <div className="sb-team">
                <span>{props.homeName}</span>
                <span className={`sb-foul ${props.homeFouls >= 5 ? "warn" : ""}`}>Ф {props.homeFouls}</span>
              </div>
              <div className="sb-score">
                <span>{props.homeScore}</span>
                <span style={{ color: "#64748b", fontWeight: 400 }}>:</span>
                <span>{props.awayScore}</span>
              </div>
              <div className="sb-team">
                <span className={`sb-foul ${props.awayFouls >= 5 ? "warn" : ""}`}>Ф {props.awayFouls}</span>
                <span>{props.awayName}</span>
              </div>
              <div className="sb-meta">
                <span className="sb-per">{props.period}Т</span>
                <span className="sb-clk">{fmtClock(props.clockSec)}</span>
              </div>
            </div>

            {props.failoverBanner && <div className="failover-banner show">{props.failoverBanner}</div>}

            {props.toast && (
              <div className="replay-toast show">
                <div>
                  <div>{props.toast.title}</div>
                  <div style={{ fontSize: 10, opacity: 0.9, fontWeight: 600 }}>{props.toast.sub}</div>
                </div>
                <div className="replay-bar">
                  <i />
                </div>
              </div>
            )}
          </div>
        </div>
      </section>

      <section className="cam-grid">
        {props.cams.map((c) => {
          const isPvw = c.id === props.pvwSlot && !c.offline;
          const isPgm = c.id === props.pgmSlot && !c.offline;
          return (
            <div
              key={c.id}
              className={`cam-card ${isPvw ? "is-pvw" : ""} ${isPgm ? "is-pgm" : ""} ${c.offline ? "is-offline" : ""}`}
              onClick={() => props.onSelectPvw(c.id)}
            >
              <div className="cam-top">
                <span>
                  <span>{c.label}</span>
                  <span className={`src-pill ${c.real ? "real" : ""}`}>{c.real ? "REAL" : "SIM"}</span>
                </span>
                <span className="tally-pill">{c.offline ? "OFFLINE" : isPgm ? "PGM" : isPvw ? "PVW" : "OFF"}</span>
              </div>
              <div className="cam-view">
                <CourtCanvas
                  cam={c}
                  width={320}
                  height={180}
                  ducking={props.ducking}
                  stream={props.whepStreams[c.id] ?? null}
                />
              </div>
              <div className="cam-telem">
                {c.fps.toFixed(0)}fps · {c.temp.toFixed(1)}°C · {c.bat.toFixed(0)}% · {c.rtt.toFixed(0)}мс
              </div>
              <div className="cam-name">{c.desc}</div>
            </div>
          );
        })}
      </section>

      <section className="deck">
        <div className="card">
          <div className="card-title">
            <span>События и повтор</span>
            <label style={{ display: "flex", alignItems: "center", gap: 4, fontWeight: 600, textTransform: "none", cursor: "pointer" }}>
              <input type="checkbox" checked={autoScore} onChange={(e) => setAutoScore(e.target.checked)} /> +1 хозяевам
            </label>
          </div>
          <button className="hero-goal" onClick={() => props.onGoalReplay(replayWin, replayAspect, autoScore)}>
            ⚡ ГОЛ + ПОВТОР + КЛИП
          </button>
          <div className="opt-row" style={{ marginTop: 6 }}>
            <span>Буфер:</span>
            <select className="field-select" value={replayWin} onChange={(e) => setReplayWin(Number(e.target.value))}>
              <option value={8}>8 сек</option>
              <option value={12}>12 сек</option>
              <option value={20}>20 сек</option>
              <option value={30}>30 сек</option>
            </select>
            <select className="field-select" value={replayAspect} onChange={(e) => setReplayAspect(e.target.value as "16:9" | "9:16")}>
              <option value="16:9">16:9</option>
              <option value="9:16">9:16</option>
            </select>
          </div>
          <div className="marker-row">
            <button className="btn-sm goal" onClick={() => props.onAddMarker("GOAL")}>
              ГОЛ
            </button>
            <button className="btn-sm foul" onClick={() => props.onAddMarker("FOUL")}>
              ФОЛ
            </button>
            <button className="btn-sm save" onClick={() => props.onAddMarker("SAVE")}>
              СЕЙВ
            </button>
            <button className="btn-sm to" onClick={() => props.onAddMarker("TIMEOUT")}>
              ТАЙМ-АУТ
            </button>
          </div>
        </div>

        <div className="card">
          <div className="card-title">
            <span>Переходы и Tally</span>
            <span style={{ fontFamily: "var(--mono)", color: "var(--accent)" }}>500 мс</span>
          </div>
          <div className="trans-row">
            <button className="btn-trans cut" onClick={() => props.onTransition("CUT")}>
              CUT
            </button>
            <button className="btn-trans mix" onClick={() => props.onTransition("MIX")}>
              MIX
            </button>
          </div>
          <div className="opt-row">
            <span>Сбрасывает старый PGM в PVW</span>
            <button className="btn-sm" onClick={props.onToggleOledLock}>
              Lock-Mode: {props.oledLock ? "ВКЛ" : "ВЫКЛ"}
            </button>
          </div>
          <div className="opt-row">
            <span style={{ fontSize: 10 }}>{props.replayStatusText}</span>
          </div>
        </div>

        <div className="card">
          <div className="card-title">
            <span>HTML5-табло (синхронное)</span>
            <button className="btn-sm" onClick={props.onTogglePeriod}>
              Период: {props.period}Т
            </button>
          </div>
          <div className="sb-ctrl-grid">
            <div className="team-ctrl">
              <input value={props.homeName} onChange={(e) => props.onTeamNamesChange(e.target.value, props.awayName)} />
              <div className="pm-row">
                <button className="btn-sm" onClick={() => props.onAdjScore("home", -1)}>
                  −1
                </button>
                <span className="pm-val">{props.homeScore}</span>
                <button className="btn-sm" onClick={() => props.onAdjScore("home", 1)}>
                  +1
                </button>
              </div>
              <div className="foul-row">
                <span>
                  Фолы: <b>{props.homeFouls}</b>
                </span>
                <span>
                  <button className="btn-sm" style={{ padding: "1px 5px" }} onClick={() => props.onAdjFoul("home", -1)}>
                    −
                  </button>
                  <button className="btn-sm" style={{ padding: "1px 5px", marginLeft: 3 }} onClick={() => props.onAdjFoul("home", 1)}>
                    +
                  </button>
                </span>
              </div>
            </div>

            <div className="clk-ctrl">
              <div className="clk-display">{fmtClock(props.clockSec)}</div>
              <button className={`btn-sm ${!props.clockRunning ? "on" : ""}`} onClick={props.onToggleClock}>
                {props.clockRunning ? "ПАУЗА" : "СТАРТ"}
              </button>
              <button className="btn-sm" onClick={props.onResetClock}>
                СБРОС
              </button>
            </div>

            <div className="team-ctrl">
              <input value={props.awayName} onChange={(e) => props.onTeamNamesChange(props.homeName, e.target.value)} />
              <div className="pm-row">
                <button className="btn-sm" onClick={() => props.onAdjScore("away", -1)}>
                  −1
                </button>
                <span className="pm-val">{props.awayScore}</span>
                <button className="btn-sm" onClick={() => props.onAdjScore("away", 1)}>
                  +1
                </button>
              </div>
              <div className="foul-row">
                <span>
                  Фолы: <b>{props.awayFouls}</b>
                </span>
                <span>
                  <button className="btn-sm" style={{ padding: "1px 5px" }} onClick={() => props.onAdjFoul("away", -1)}>
                    −
                  </button>
                  <button className="btn-sm" style={{ padding: "1px 5px", marginLeft: 3 }} onClick={() => props.onAdjFoul("away", 1)}>
                    +
                  </button>
                </span>
              </div>
            </div>
          </div>
        </div>
      </section>

      <section className="card">
        <div className="card-title">
          <span>Таймлайн событий матча (`event.mark` → SQLite)</span>
          <button className="btn-sm" onClick={props.onClearTimeline}>
            Очистить локально
          </button>
        </div>
        <div className="timeline">
          {props.events.length === 0 ? (
            <span className="ev-empty">Событий пока нет. Нажмите «ГОЛ + ПОВТОР + КЛИП» или маркер.</span>
          ) : (
            props.events.map((ev, idx) => (
              <span
                key={`${ev.clock}-${ev.tag}-${idx}`}
                className={`ev-tag ${ev.tag}`}
                onClick={() => props.onShowToast(`▶ ${ev.label}`, `${ev.clock} (${ev.period}Т) · КАМ ${ev.cam}`)}
              >
                {ev.clock} · {ev.period}Т · {ev.label} · КАМ {ev.cam}
              </span>
            ))
          )}
        </div>
      </section>
    </>
  );
}
