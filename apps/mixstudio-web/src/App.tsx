import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { AudioMixerPanel } from "./components/AudioMixer/AudioMixerPanel";
import { fmtTimecode } from "./components/CourtCanvas";
import { LogDrawer } from "./components/LogDrawer";
import { OcrConfirmView } from "./components/Modules/OcrConfirmView";
import { SidelineAndConsentView } from "./components/Modules/SidelineAndConsentView";
import { OperatorView } from "./components/OperatorView/OperatorView";
import { ReplayBufferView } from "./components/ReplayBuffer/ReplayBufferView";
import { SetupWizardView } from "./components/SetupWizard/SetupWizardView";
import {
  DEFAULT_CAMERA_CONTROLS,
  INITIAL_DSK_LAYERS,
  StudioProDock,
  type CameraControlValues,
  type ControlWheelParam,
  type DskLayerState,
} from "./components/StudioProDock/StudioProDock";
import { SwitcherView } from "./components/Switcher/SwitcherView";
import {
  formatBindingKey,
  loadControlMap,
  resolveActionFromKeyboardEvent,
  type ControlBinding,
} from "./services/hardwareControlMap";
import { WhepStreamManager } from "./services/whepClient";
import { attachWebMidi } from "./services/webMidi";
import { buildWsUrlWithToken, defaultWsUrl, makeUuid, redactEnvelopeForLog } from "./services/wsClient";
import type {
  CameraSlotState,
  Envelope,
  MatchEventItem,
  MessageType,
  MixerChannel,
  ScoreUpdatePayload,
  StudioTab,
  WsLogEntry,
} from "./types/studio";

const INITIAL_CAMS: CameraSlotState[] = [
  { id: 1, label: "КАМ 1", desc: "Общий план (Широкий)", fps: 60, temp: 34, bat: 94, rtt: 11, ntp: 0.4, view: "wide", offline: false, real: false },
  { id: 2, label: "КАМ 2", desc: "Левый фланг / Ворота А", fps: 60, temp: 36, bat: 88, rtt: 13, ntp: 0.6, view: "left", offline: false, real: false },
  { id: 3, label: "КАМ 3", desc: "Правый фланг / Ворота Б", fps: 60, temp: 35, bat: 91, rtt: 14, ntp: 0.5, view: "right", offline: false, real: false },
  { id: 4, label: "КАМ 4", desc: "Комментатор / Боковая", fps: 50, temp: 32, bat: 96, rtt: 9, ntp: 0.3, view: "side", offline: false, real: false },
];

const INITIAL_MIXER: MixerChannel[] = [
  { id: "ch1", name: "КАМ 1 · Зал", gain: 72, mute: false, delayMs: 0, role: "cam1" },
  { id: "ch2", name: "КАМ 2 · Вор. А", gain: 68, mute: false, delayMs: 0, role: "cam2" },
  { id: "ch3", name: "КАМ 3 · Вор. Б", gain: 68, mute: false, delayMs: 0, role: "cam3" },
  { id: "ch4", name: "КАМ 4 · Комм.", gain: 84, mute: false, delayMs: 0, role: "comm" },
  { id: "master", name: "MASTER OUT", gain: 88, mute: false, delayMs: 0, role: "master" },
];

function fmtClock(sec: number): string {
  const s = Math.max(0, Math.floor(sec));
  return `${String(Math.floor(s / 60)).padStart(2, "0")}:${String(s % 60).padStart(2, "0")}`;
}

export function App() {
  const searchParams = useMemo(() => new URLSearchParams(window.location.search), []);
  const apiBase = useMemo(
    () => (window.location.protocol === "http:" || window.location.protocol === "https:" ? window.location.origin : "http://localhost:8080"),
    []
  );

  const [tab, setTab] = useState<StudioTab>("switcher");
  const [operatorMode, setOperatorMode] = useState<boolean>(true);
  const [showLogDrawer, setShowLogDrawer] = useState<boolean>(false);
  const [safeMode, setSafeMode] = useState<boolean>(false);
  const [computePill, setComputePill] = useState<string | null>(null);
  const [showPgmOutModal, setShowPgmOutModal] = useState<boolean>(false);
  const [pgmOutRunning, setPgmOutRunning] = useState<boolean>(false);
  const [pgmOutUrl1, setPgmOutUrl1] = useState<string>("rtmps://a.rtmp.youtube.com/live2/");
  const [pgmOutUrl2, setPgmOutUrl2] = useState<string>("");
  const [showAuthBar, setShowAuthBar] = useState<boolean>(
    () => !(searchParams.get("token") || sessionStorage.getItem("mixcam_token"))
  );
  const [wsUrl, setWsUrl] = useState<string>(
    () => searchParams.get("ws") || sessionStorage.getItem("mixcam_ws_url") || defaultWsUrl()
  );
  const [token, setToken] = useState<string>(
    () => searchParams.get("token") || sessionStorage.getItem("mixcam_token") || ""
  );

  useEffect(() => {
    if (!token) {
      setComputePill(null);
      return;
    }
    let cancelled = false;
    const poll = async () => {
      try {
        const res = await fetch(`${apiBase}/api/system/compute`, {
          headers: { Authorization: `Bearer ${token}` },
        });
        if (!res.ok) return;
        const data = await res.json();
        if (cancelled) return;
        const load = data.host_load ?? {};
        const caps = data.capabilities ?? {};
        const gpu = caps.cuda_available
          ? "CUDA"
          : (caps.ffmpeg_hw_encoders?.length ?? 0) > 0
          ? "HW"
          : "CPU";
        setComputePill(`${gpu} ${Math.round(load.cpu_percent ?? 0)}%/${Math.round(load.memory_percent ?? 0)}%`);
      } catch {
        // Ignore transient network errors
      }
    };
    poll();
    const id = window.setInterval(poll, 15000);
    return () => {
      cancelled = true;
      window.clearInterval(id);
    };
  }, [apiBase, token]);
  const [matchId, setMatchId] = useState<string>(() => searchParams.get("match_id") || "futsal_pilot_01");

  const [wsOnline, setWsOnline] = useState(false);
  const [wsStatusText, setWsStatusText] = useState("WS: нужен токен (демо)");
  const [wsStatusCls, setWsStatusCls] = useState<"ok" | "warn" | "err">("warn");

  const [cams, setCams] = useState<CameraSlotState[]>(INITIAL_CAMS);
  const [pvwSlot, setPvwSlot] = useState(1);
  const [pgmSlot, setPgmSlot] = useState(2);
  const [prevPgmSlot, setPrevPgmSlot] = useState<number | null>(null);
  const [oledLock, setOledLock] = useState(true);
  const [recording, setRecording] = useState(false);
  const [failoverActive, setFailoverActive] = useState(false);
  const [failoverBanner, setFailoverBanner] = useState<string | null>(null);

  const [homeName, setHomeName] = useState("МИКА");
  const [awayName, setAwayName] = useState("АРСЕНАЛ");
  const [homeScore, setHomeScore] = useState(0);
  const [awayScore, setAwayScore] = useState(0);
  const [homeFouls, setHomeFouls] = useState(0);
  const [awayFouls, setAwayFouls] = useState(0);
  const [period, setPeriod] = useState(1);
  const [clockSec, setClockSec] = useState(0);
  const [clockRunning, setClockRunning] = useState(false);
  const [pendingOcr, setPendingOcr] = useState<ScoreUpdatePayload | null>(null);

  const [mixer, setMixer] = useState<MixerChannel[]>(INITIAL_MIXER);
  const [afv2, setAfv2] = useState(true);
  const [ducking, setDucking] = useState(false);

  const [cameraControls, setCameraControls] = useState<Record<number, CameraControlValues>>({});
  const [dskLayers, setDskLayers] = useState<DskLayerState[]>(INITIAL_DSK_LAYERS);
  const [cleanFeedActive, setCleanFeedActive] = useState(false);
  const [controlMap] = useState<ControlBinding[]>(() => loadControlMap());
  const [lastHotkey, setLastHotkey] = useState<string | null>(null);

  const [events, setEvents] = useState<MatchEventItem[]>([]);
  const [logs, setLogs] = useState<WsLogEntry[]>([]);
  const [replayStatusText, setReplayStatusText] = useState("Повторы: Control-plane / LGPL FFmpeg worker");
  const [toast, setToast] = useState<{ title: string; sub: string } | null>(null);
  const [consentInfo, setConsentInfo] = useState({ verified: false, active: 0, total: 0 });

  const [whepEnabled, setWhepEnabled] = useState(false);

  const midiHandlersRef = useRef({
    onSelectPvw: (_slot: number) => {},
    onTransition: (_mode: "CUT" | "MIX") => {},
    onGoalReplay: () => {},
    onToggleRec: () => {},
    onMixerGain: (_idx: number, _gain: number) => {},
  });
  midiHandlersRef.current = {
    onSelectPvw: (slot) => {
      const cam = cams.find((c) => c.id === slot);
      if (!cam || cam.offline) return;
      setPvwSlot(slot);
      setLastHotkey(`MIDI → PVW КАМ ${slot}`);
    },
    onTransition: (mode) => {
      const cam = cams.find((c) => c.id === pvwSlot);
      if (!cam || cam.offline) return;
      const oldPgm = pgmSlot;
      const newPgm = pvwSlot;
      const nextPvw = oldPgm === newPgm ? (newPgm % 4) + 1 : oldPgm;
      setPgmSlot(newPgm);
      setPvwSlot(nextPvw);
      setLastHotkey(`MIDI → ${mode} (PGM КАМ ${newPgm})`);
      emitWS("scene.switch", { scene_id: `cam${newPgm}_main`, transition: mode, dur_ms: mode === "MIX" ? 500 : 0 }, "scene");
    },
    onGoalReplay: () => {
      setLastHotkey("MIDI → GOAL REPLAY");
      emitWS("replay.trigger", { slot: pgmSlot, window_sec: 12, aspect: "16:9", tag: "GOAL" }, "replay");
    },
    onToggleRec: () => {
      setRecording((r) => !r);
      setLastHotkey("MIDI → REC");
    },
    onMixerGain: (idx, gain) => {
      setMixer((prev) => prev.map((ch, i) => (i === idx ? { ...ch, gain } : ch)));
    },
  };

  useEffect(() => {
    return attachWebMidi({
      onSelectPvw: (s) => midiHandlersRef.current.onSelectPvw(s),
      onTransition: (m) => midiHandlersRef.current.onTransition(m),
      onGoalReplay: () => midiHandlersRef.current.onGoalReplay(),
      onToggleRec: () => midiHandlersRef.current.onToggleRec(),
      onMixerGain: (i, g) => midiHandlersRef.current.onMixerGain(i, g),
      onDeviceStatus: (names) => {
        if (names.length > 0) setLastHotkey(`MIDI: ${names[0]}`);
      },
    });
  }, []);

  useEffect(() => {
    const onKeyDown = (e: KeyboardEvent) => {
      const action = resolveActionFromKeyboardEvent(controlMap, e);
      if (!action) return;
      const binding = controlMap.find((b) => b.action === action);
      const keyLabel = binding ? formatBindingKey(binding.key) : e.code;

      if (action === "pvw_cam1" || action === "pvw_cam2" || action === "pvw_cam3" || action === "pvw_cam4") {
        const slot = Number(action.slice(-1));
        const cam = cams.find((c) => c.id === slot);
        if (!cam || cam.offline) return;
        e.preventDefault();
        setPvwSlot(slot);
        setLastHotkey(`${keyLabel} → PVW КАМ ${slot}`);
        if (pvwSlot !== slot && pvwSlot !== pgmSlot) {
          emitWS("tally.set", { slot: pvwSlot, state: "OFF", lock_oled: oledLock }, "tally");
        }
        emitWS("tally.set", { slot, state: "PVW", lock_oled: oledLock }, "tally");
      } else if (action === "transition_cut") {
        e.preventDefault();
        const cam = cams.find((c) => c.id === pvwSlot);
        if (!cam || cam.offline) return;
        const oldPgm = pgmSlot;
        const newPgm = pvwSlot;
        const nextPvw = oldPgm === newPgm ? (newPgm % 4) + 1 : oldPgm;
        setPgmSlot(newPgm);
        setPvwSlot(nextPvw);
        setLastHotkey(`${keyLabel} → CUT (PGM КАМ ${newPgm})`);
        emitWS("scene.switch", { scene_id: `cam${newPgm}_main`, transition: "CUT", dur_ms: 0 }, "scene");
        if (oldPgm !== newPgm) {
          emitWS("tally.set", { slot: oldPgm, state: nextPvw === oldPgm ? "PVW" : "OFF", lock_oled: oledLock }, "tally");
        }
        emitWS("tally.set", { slot: newPgm, state: "PGM", lock_oled: oledLock }, "tally");
      } else if (action === "transition_mix") {
        e.preventDefault();
        const cam = cams.find((c) => c.id === pvwSlot);
        if (!cam || cam.offline) return;
        const oldPgm = pgmSlot;
        const newPgm = pvwSlot;
        const nextPvw = oldPgm === newPgm ? (newPgm % 4) + 1 : oldPgm;
        setPgmSlot(newPgm);
        setPvwSlot(nextPvw);
        setLastHotkey(`${keyLabel} → MIX 500мс (PGM КАМ ${newPgm})`);
        emitWS("scene.switch", { scene_id: `cam${newPgm}_main`, transition: "MIX", dur_ms: 500 }, "scene");
        if (oldPgm !== newPgm) {
          emitWS("tally.set", { slot: oldPgm, state: nextPvw === oldPgm ? "PVW" : "OFF", lock_oled: oledLock }, "tally");
        }
        emitWS("tally.set", { slot: newPgm, state: "PGM", lock_oled: oledLock }, "tally");
      } else if (action === "goal_replay") {
        e.preventDefault();
        const nextHome = homeScore + 1;
        setHomeScore(nextHome);
        emitScoreUpdate({ home: nextHome });
        const clk = fmtClock(clockSec);
        setEvents((prev) => [{ tag: "GOAL", label: "ГОЛ", clock: clk, period, cam: pgmSlot }, ...prev]);
        setLastHotkey(`${keyLabel} → ГОЛ + Повтор (КАМ ${pgmSlot})`);
        showToast("⚡ ГОЛ · ПОВТОР", `Хоткей ${keyLabel} · КАМ ${pgmSlot} · 12 сек · 16:9`);
        emitWS("event.mark", { match_id: matchId, tag: "GOAL", slot: pgmSlot, clock: clk, clock_sec: clockSec, period, consent_verified: consentInfo.verified, public_export_allowed: false, source: "manual" }, "replay");
        emitWS("replay.trigger", { slot: pgmSlot, window_sec: 12, aspect: "16:9", tag: "GOAL", auto_export_clip: true }, "replay");
      } else if (action === "toggle_clean_feed") {
        e.preventDefault();
        setCleanFeedActive((prev) => {
          const next = !prev;
          setLastHotkey(`${keyLabel} → Clean Feed ${next ? "ВКЛ" : "ВЫКЛ"}`);
          return next;
        });
      }
    };
    window.addEventListener("keydown", onKeyDown);
    return () => window.removeEventListener("keydown", onKeyDown);
  }, [controlMap, cams, pvwSlot, pgmSlot, oledLock, homeScore, clockSec, period, matchId, consentInfo.verified]);
  const [whepStreams, setWhepStreams] = useState<Record<number, MediaStream | null>>({});
  const whepRef = useRef(new WhepStreamManager());

  const socketRef = useRef<WebSocket | null>(null);
  const authBlockedRef = useRef(false);
  const retryDelayRef = useRef(2000);
  const retryTimerRef = useRef<number | null>(null);
  const toastTimerRef = useRef<number | null>(null);

  const showToast = useCallback((title: string, sub: string) => {
    setToast({ title, sub });
    if (toastTimerRef.current) window.clearTimeout(toastTimerRef.current);
    toastTimerRef.current = window.setTimeout(() => setToast(null), 3100);
  }, []);

  const appendLog = useCallback(<T extends MessageType, P>(prefix: string, msg: Envelope<T, P>, cls: string) => {
    const safe = redactEnvelopeForLog(msg);
    setLogs((prev) => [
      {
        type: `${prefix} ${msg.type}`,
        cls,
        json: JSON.stringify(safe, null, 2),
        time: new Date().toLocaleTimeString("ru-RU"),
      },
      ...prev.slice(0, 59),
    ]);
  }, []);

  const emitWS = useCallback(
    <T extends MessageType, P>(type: T, payload: P, cls = "") => {
      const msg: Envelope<T, P> = {
        id: makeUuid(),
        type,
        ts_ms: Date.now(),
        token,
        payload,
      };
      const ws = socketRef.current;
      if (ws && ws.readyState === WebSocket.OPEN) {
        ws.send(JSON.stringify(msg));
        appendLog("→", msg, cls);
      } else {
        appendLog("LOCAL", msg, cls);
      }
    },
    [appendLog, token]
  );

  const applyIncoming = useCallback(
    (msg: Envelope) => {
      if (!msg || !msg.type || !msg.payload) return;
      const p = msg.payload as Record<string, unknown>;

      if (msg.type === "error") {
        appendLog("←", msg, "err");
        const code = Number(p.code ?? 4009);
        if (code === 4001) {
          authBlockedRef.current = true;
          setWsOnline(false);
          setWsStatusText("WS: 4001 неверный токен");
          setWsStatusCls("err");
          setShowAuthBar(true);
        } else if (code === 4029) {
          showToast("⚠ ТЕРМО / БАТАРЕЯ (4029)", String(p.detail ?? "Проверьте камеры"));
        } else {
          showToast(`⚠ ОШИБКА ${code}`, String(p.name ?? p.detail ?? ""));
        }
        return;
      }

      if (msg.type === "replay.ready") {
        const mode = p.simulated ? "симуляция" : "готов (FFmpeg)";
        setReplayStatusText(`Последний клип: ${String(p.clip_id)} (${String(p.latency_ms ?? "?")} мс, ${mode})`);
        appendLog("←", msg, "replay");
        return;
      }

      if (msg.type === "camera.register") {
        const slot = Number(p.slot);
        setCams((prev) =>
          prev.map((c) =>
            c.id === slot
              ? { ...c, label: String(p.label || c.label), desc: `${String(p.os || "cam")} · ${String(p.tier || "")}`.trim(), offline: false, real: true }
              : c
          )
        );
        appendLog("←", msg, "tally");
      } else if (msg.type === "telemetry.report") {
        const slot = Number(p.slot);
        setCams((prev) =>
          prev.map((c) =>
            c.id === slot
              ? {
                  ...c,
                  fps: Number(p.fps_avg ?? c.fps),
                  temp: Number(p.temp_c ?? c.temp),
                  bat: Number(p.bat_pct ?? c.bat),
                  rtt: Number(p.rtt_ms ?? c.rtt),
                  ntp: Number(p.ntp_off_ms ?? c.ntp),
                  offline: false,
                  real: true,
                }
              : c
          )
        );
      } else if (msg.type === "score.update") {
        const sp = p as unknown as ScoreUpdatePayload;
        if (sp.pending_confirmation) {
          setPendingOcr(sp);
          appendLog("←", msg, "score");
          return;
        }
        setPendingOcr(null);
        if (typeof sp.home_name === "string" && sp.home_name) setHomeName(sp.home_name);
        if (typeof sp.away_name === "string" && sp.away_name) setAwayName(sp.away_name);
        if (typeof sp.home === "number") setHomeScore(sp.home);
        if (typeof sp.away === "number") setAwayScore(sp.away);
        if (typeof sp.home_fouls === "number") setHomeFouls(sp.home_fouls);
        if (typeof sp.away_fouls === "number") setAwayFouls(sp.away_fouls);
        if (typeof sp.period === "number") setPeriod(sp.period);
        if (typeof sp.clock_sec === "number") setClockSec(sp.clock_sec);
        else if (typeof sp.clock === "string" && /^\d{2,3}:[0-5]\d$/.test(sp.clock)) {
          const [m, s] = sp.clock.split(":").map(Number);
          setClockSec(m * 60 + s);
        }
        if (typeof sp.clock_running === "boolean") setClockRunning(sp.clock_running);
        appendLog("←", msg, "score");
      } else if (msg.type === "tally.set") {
        const s = Number(p.slot);
        if (p.state === "PVW") setPvwSlot(s);
        if (p.state === "PGM") setPgmSlot(s);
        appendLog("←", msg, "tally");
      } else if (msg.type === "scene.switch") {
        const m = String(p.scene_id || "").match(/cam(\d)/);
        if (m) setPgmSlot(Number(m[1]));
        appendLog("←", msg, "scene");
      } else if (msg.type === "event.mark") {
        const tag = String(p.tag || "HIGHLIGHT");
        setEvents((prev) => [
          {
            tag,
            label: tag,
            clock: String(p.clock || fmtClock(Number(p.clock_sec || 0))),
            period: Number(p.period || 1),
            cam: Number(p.slot || 1),
          },
          ...prev,
        ]);
        appendLog("←", msg, "replay");
      } else if (msg.type === "replay.trigger") {
        showToast(`⚡ ${String(p.tag || "ПОВТОР")}`, `КАМ ${String(p.slot || 1)} · ${String(p.window_sec || 10)} сек`);
        appendLog("←", msg, "replay");
      } else if (msg.type === "failover.promote") {
        const f = Number(p.failed_slot);
        const pr = Number(p.promoted_slot);
        setCams((prev) => prev.map((c) => (c.id === f ? { ...c, offline: true } : c)));
        if (pr >= 1 && pr <= 4) setPgmSlot(pr);
        setFailoverBanner(`⚠ FAILOVER: КАМ ${f} → КАМ ${pr}`);
        showToast("⚠ FAILOVER", `КАМ ${f} → КАМ ${pr}`);
        appendLog("←", msg, "failover");
      }
    },
    [appendLog, showToast]
  );

  const connectWS = useCallback(
    (manual = false) => {
      if (retryTimerRef.current) window.clearTimeout(retryTimerRef.current);
      if (authBlockedRef.current && !manual) return;
      if (!token) {
        setWsOnline(false);
        setWsStatusText("WS: нужен токен (демо)");
        setWsStatusCls("warn");
        return;
      }
      if (socketRef.current && (socketRef.current.readyState === WebSocket.OPEN || socketRef.current.readyState === WebSocket.CONNECTING)) {
        if (!manual) return;
        socketRef.current.close();
      }
      const ws = new WebSocket(buildWsUrlWithToken(wsUrl, token));
      socketRef.current = ws;
      ws.onopen = () => {
        retryDelayRef.current = 2000;
        setWsOnline(true);
        setWsStatusText("WS: Онлайн (/ws/v1)");
        setWsStatusCls("ok");
        setShowAuthBar(false);
      };
      ws.onmessage = (ev) => {
        try {
          const parsed = JSON.parse(ev.data) as Envelope;
          if (parsed.type === "ack") return;
          applyIncoming(parsed);
        } catch {
          // ignore
        }
      };
      ws.onerror = () => {
        setWsOnline(false);
        setWsStatusText("WS: ошибка / демо");
        setWsStatusCls("warn");
      };
      ws.onclose = (ev) => {
        setWsOnline(false);
        if (ev.code === 4001) {
          authBlockedRef.current = true;
          setWsStatusText("WS: 4001 неверный токен");
          setWsStatusCls("err");
          setShowAuthBar(true);
          return;
        }
        setWsStatusText("WS: Откл. (переподкл.)");
        setWsStatusCls("warn");
        retryTimerRef.current = window.setTimeout(() => connectWS(false), retryDelayRef.current);
        retryDelayRef.current = Math.min(20000, Math.round(retryDelayRef.current * 1.5));
      };
    },
    [applyIncoming, token, wsUrl]
  );

  useEffect(() => {
    if (token) connectWS(false);
    return () => {
      if (retryTimerRef.current) window.clearTimeout(retryTimerRef.current);
      socketRef.current?.close();
    };
  }, [connectWS, token]);

  useEffect(() => {
    if (!clockRunning) return;
    const id = window.setInterval(() => setClockSec((s) => s + 1), 1000);
    return () => window.clearInterval(id);
  }, [clockRunning]);

  function emitScoreUpdate(overrides: Partial<ScoreUpdatePayload> = {}) {
    const nextClockSec = overrides.clock_sec ?? clockSec;
    emitWS(
      "score.update",
      {
        home_name: overrides.home_name ?? homeName,
        away_name: overrides.away_name ?? awayName,
        home: overrides.home ?? homeScore,
        away: overrides.away ?? awayScore,
        home_fouls: overrides.home_fouls ?? homeFouls,
        away_fouls: overrides.away_fouls ?? awayFouls,
        period: overrides.period ?? period,
        clock: fmtClock(nextClockSec),
        clock_sec: nextClockSec,
        clock_running: overrides.clock_running ?? clockRunning,
        source: overrides.source ?? "manual",
        conf: overrides.conf ?? 1.0,
        ...overrides,
      },
      "score"
    );
  }

  async function toggleWhep() {
    if (whepEnabled) {
      whepRef.current.detachAll();
      setWhepStreams({});
      setWhepEnabled(false);
      return;
    }
    setWhepEnabled(true);
    const next: Record<number, MediaStream | null> = {};
    for (const c of cams) {
      next[c.id] = await whepRef.current.attach(c.id);
    }
    setWhepStreams(next);
  }

  const pgmCam = cams.find((c) => c.id === pgmSlot) ?? cams[0];

  return (
    <>
      <header className="topbar">
        <div className="brand-group">
          <span className="logo-dot" />
          <div>
            <div className="brand-title">MixStudio v1.5 · React + TypeScript Пульт</div>
            <div className="brand-sub">Футзал 5×5 · MixCam Control v0.1 (/ws/v1 + WHEP + SQLite + Consent Gate)</div>
          </div>
        </div>
        <div className="top-badges">
          <span className="chip live">● ЭФИР · PGM {pgmCam.label}</span>
          <span className={`chip ${wsStatusCls}`}>{wsStatusText}</span>
          <span className={`chip ${consentInfo.verified ? "ok" : "warn"}`}>
            Согласия: {consentInfo.total ? `${consentInfo.active}/${consentInfo.total}` : "не проверены"}
          </span>
          <button className={`btn-top ${whepEnabled ? "tab-active" : ""}`} onClick={toggleWhep}>
            WHEP: {whepEnabled ? "ВКЛ" : "ВЫКЛ"}
          </button>
          <button className="btn-top" onClick={() => setShowAuthBar((v) => !v)}>
            Токен / WS
          </button>
          <button
            className={`btn-top ${recording ? "rec-on" : ""}`}
            disabled={safeMode && recording}
            title={safeMode && recording ? "Отключите Safe Mode для остановки записи" : undefined}
            onClick={() => {
              if (safeMode && recording) return;
              const next = !recording;
              setRecording(next);
              emitWS(
                next ? "recording.start" : "recording.stop",
                next
                  ? {
                      match_id: matchId,
                      targets: ["cam1", "cam2", "cam3", "cam4", "pgm"],
                      tc_start: fmtTimecode(clockSec),
                      profile: "wifi_10mbps_1080p60",
                      consent_verified: consentInfo.verified,
                    }
                  : { match_id: matchId, finalize: true },
                "scene"
              );
            }}
          >
            {recording ? "■ СТОП ЗАПИСЬ" : "● ЗАПИСЬ fMP4"}
          </button>
          <button
            className={`btn-top ${failoverActive ? "active" : ""}`}
            disabled={safeMode}
            title={safeMode ? "Отключите Safe Mode для ручного Failover" : undefined}
            onClick={() => {
              if (safeMode) return;
              if (!failoverActive) {
                const failed = pgmSlot;
                const backup = cams.find((c) => !c.offline && c.id !== failed)?.id ?? 1;
                setCams((prev) => prev.map((c) => (c.id === failed ? { ...c, offline: true } : c)));
                setPgmSlot(backup);
                setFailoverActive(true);
                setFailoverBanner(`⚠ FAILOVER: КАМ ${failed} → КАМ ${backup}`);
                emitWS("failover.promote", { failed_slot: failed, promoted_slot: backup, reason: "manual_test_failover", at_tc: fmtTimecode(clockSec), auto: false }, "failover");
                emitWS("tally.set", { slot: backup, state: "PGM", lock_oled: oledLock }, "tally");
              } else {
                setCams((prev) => prev.map((c) => ({ ...c, offline: false })));
                setFailoverActive(false);
                setFailoverBanner(null);
                emitWS("tally.set", { slot: pvwSlot, state: "PVW", lock_oled: oledLock }, "tally");
              }
            }}
          >
            {failoverActive ? "↻ ВОССТАНОВИТЬ" : "⚡ FAILOVER"}
          </button>
          <button
            className={`btn-top ${operatorMode ? "tab-active" : ""}`}
            onClick={() => {
              setTab("switcher");
              setOperatorMode((v) => !v);
            }}
            title="Переключить вид: компактный Оператор / расширенная Студия"
          >
            {operatorMode ? "🎛 Оператор" : "📋 Студия"}
          </button>
          <button
            className={`btn-top ${safeMode ? "active" : ""}`}
            style={safeMode ? { background: "#ca8a04", borderColor: "#facc15", color: "#fff" } : undefined}
            onClick={() => setSafeMode((v) => !v)}
            title="Защита от случайного нажатия СТОП ЗАПИСЬ / FAILOVER / ФИНАЛ"
          >
            {safeMode ? "🔒 Safe: ВКЛ" : "🔓 Safe"}
          </button>
          <button
            className={`btn-top ${showLogDrawer ? "active" : ""}`}
            onClick={() => setShowLogDrawer((v) => !v)}
            title="Показать / скрыть журнал WebSocket-событий"
          >
            Лог ({logs.length})
          </button>
          {computePill && (
            <span
              className="pill"
              title="Нагрузка Control Plane CPU% / RAM% и активный бэкенд (GET /api/system/compute)"
              style={{ fontFamily: "monospace", fontSize: 10 }}
            >
              {computePill}
            </span>
          )}
          <button
            className={`btn-top ${pgmOutRunning ? "rec-on" : ""}`}
            onClick={() => setShowPgmOutModal((v) => !v)}
            title="Настройка выходного стрима PGM (RTMP/SRT на 1–3 площадки, Stage 2)"
          >
            {pgmOutRunning ? "📡 ЭФИР: LIVE" : "📡 Эфир Out"}
          </button>
        </div>
      </header>

      <nav className="nav-tabs">
        {(
          [
            ["switcher", "1. Эфирный пульт"],
            ["wizard", "2. Мастер 10 с / QR"],
            ["replay", "3. Буфер повторов"],
            ["ocr", "4. OCR-табло"],
            ["modules", "5. Боковая линия / Согласия"],
          ] as [StudioTab, string][]
        ).map(([id, label]) => (
          <button key={id} className={`btn-top ${tab === id ? "tab-active" : ""}`} onClick={() => setTab(id)}>
            {label}
          </button>
        ))}
      </nav>

      <div className="workspace" style={!showLogDrawer ? { gridTemplateColumns: "1fr" } : undefined}>
        <div className="main-col">
          {showAuthBar && (
            <div className="auth-bar">
              <strong style={{ fontSize: 11, color: "#fde68a" }}>Подключение к Control Plane:</strong>
              <input value={wsUrl} onChange={(e) => setWsUrl(e.target.value)} style={{ width: 230 }} placeholder="ws://localhost:8080/ws/v1" />
              <input type="password" value={token} onChange={(e) => setToken(e.target.value)} style={{ width: 210 }} placeholder="MIXCAM_AUTH_TOKEN или JWT" />
              <input value={matchId} onChange={(e) => setMatchId(e.target.value)} style={{ width: 150 }} placeholder="match_id" />
              <button
                className="btn-sm on"
                onClick={() => {
                  sessionStorage.setItem("mixcam_ws_url", wsUrl);
                  if (token) sessionStorage.setItem("mixcam_token", token);
                  authBlockedRef.current = false;
                  retryDelayRef.current = 2000;
                  connectWS(true);
                }}
              >
                Подключиться
              </button>
              <button
                className="btn-sm"
                onClick={() => {
                  setToken("");
                  sessionStorage.removeItem("mixcam_token");
                  socketRef.current?.close();
                }}
              >
                Сбросить токен
              </button>
            </div>
          )}

          {tab === "switcher" && (
            <>
              {operatorMode ? (
                <OperatorView
                  cams={cams}
                  pvwSlot={pvwSlot}
                  pgmSlot={pgmSlot}
                  canUndoCut={prevPgmSlot !== null && prevPgmSlot !== pgmSlot}
                  ducking={ducking}
                  homeName={homeName}
                  awayName={awayName}
                  homeScore={homeScore}
                  awayScore={awayScore}
                  homeFouls={homeFouls}
                  awayFouls={awayFouls}
                  period={period}
                  clockSec={clockSec}
                  clockRunning={clockRunning}
                  recording={recording}
                  toast={toast}
                  failoverBanner={failoverBanner}
                  whepStreams={whepStreams}
                  dskLayers={dskLayers}
                  cleanFeedActive={cleanFeedActive}
                  cameraControls={cameraControls}
                  lastHotkey={lastHotkey}
                  safeMode={safeMode}
                  events={events}
                  apiBase={apiBase}
                  token={token}
                  onSelectPvw={(slot) => {
                    if (slot <= 4) {
                      const cam = cams.find((c) => c.id === slot);
                      if (!cam || cam.offline) return;
                    }
                    const oldPvw = pvwSlot;
                    setPvwSlot(slot);
                    if (oldPvw <= 4 && oldPvw !== slot && oldPvw !== pgmSlot) {
                      emitWS("tally.set", { slot: oldPvw, state: "OFF", lock_oled: oledLock }, "tally");
                    }
                    if (slot <= 4) {
                      emitWS("tally.set", { slot, state: "PVW", lock_oled: oledLock }, "tally");
                    }
                  }}
                  onTransition={(mode) => {
                    if (pvwSlot <= 4) {
                      const target = cams.find((c) => c.id === pvwSlot);
                      if (!target || target.offline) return;
                    }
                    const oldPgm = pgmSlot;
                    const newPgm = pvwSlot;
                    const nextPvw = oldPgm === newPgm ? (newPgm % 4) + 1 : oldPgm;
                    setPrevPgmSlot(oldPgm);
                    setPgmSlot(newPgm);
                    setPvwSlot(nextPvw);
                    emitWS("scene.switch", { scene_id: newPgm <= 4 ? `cam${newPgm}_main` : `media_${newPgm}`, transition: mode, dur_ms: mode === "MIX" ? 500 : 0 }, "scene");
                    if (oldPgm <= 4 && oldPgm !== newPgm) {
                      emitWS("tally.set", { slot: oldPgm, state: nextPvw === oldPgm ? "PVW" : "OFF", lock_oled: oledLock }, "tally");
                    }
                    if (newPgm <= 4) {
                      emitWS("tally.set", { slot: newPgm, state: "PGM", lock_oled: oledLock }, "tally");
                    }
                  }}
                  onUndoCut={() => {
                    if (prevPgmSlot === null || prevPgmSlot === pgmSlot) return;
                    const restore = prevPgmSlot;
                    const oldPgm = pgmSlot;
                    setPrevPgmSlot(oldPgm);
                    setPgmSlot(restore);
                    setPvwSlot(oldPgm);
                    showToast("↩ ОТКАТ", `PGM возвращён на ${restore <= 4 ? `КАМ ${restore}` : `СЛОТ ${restore}`}`);
                    emitWS("scene.switch", { scene_id: restore <= 4 ? `cam${restore}_main` : `media_${restore}`, transition: "CUT", dur_ms: 0 }, "scene");
                    if (oldPgm <= 4) emitWS("tally.set", { slot: oldPgm, state: "PVW", lock_oled: oledLock }, "tally");
                    if (restore <= 4) emitWS("tally.set", { slot: restore, state: "PGM", lock_oled: oledLock }, "tally");
                  }}
                  onToggleDskLayer={(id) => {
                    setDskLayers((prev) =>
                      prev.map((layer) => (layer.id === id ? { ...layer, visible: !layer.visible } : layer))
                    );
                  }}
                  onToggleCleanFeed={() => setCleanFeedActive((prev) => !prev)}
                  onToggleRecording={() => {
                    if (safeMode && recording) return;
                    const next = !recording;
                    setRecording(next);
                    emitWS(
                      next ? "recording.start" : "recording.stop",
                      next
                        ? {
                            match_id: matchId,
                            targets: ["cam1", "cam2", "cam3", "cam4", "pgm"],
                            tc_start: fmtTimecode(clockSec),
                            profile: "wifi_10mbps_1080p60",
                            consent_verified: consentInfo.verified,
                          }
                        : { match_id: matchId, finalize: true },
                      "scene"
                    );
                  }}
                  onRunMacro={(macro) => {
                    if (macro === "start_half") {
                      setCleanFeedActive(false);
                      setDskLayers((prev) => prev.map((l) => (l.id === "scoreboard" ? { ...l, visible: true } : l)));
                      setClockRunning(true);
                      emitScoreUpdate({ clock_running: true });
                      showToast("▶ СТАРТ ТАЙМА", "Табло ВКЛ · Таймер запущен");
                    } else if (macro === "halftime") {
                      setClockRunning(false);
                      emitScoreUpdate({ clock_running: false });
                      setDskLayers((prev) => prev.map((l) => (l.id === "lower_third" ? { ...l, visible: true } : l)));
                      showToast("⏸ ПЕРЕРЫВ", "Таймер на паузе · Титр счёта ВКЛ");
                    } else if (macro === "final") {
                      if (safeMode) return;
                      setClockRunning(false);
                      emitScoreUpdate({ clock_running: false });
                      if (recording) {
                        setRecording(false);
                        emitWS("recording.stop", { match_id: matchId, finalize: true }, "scene");
                      }
                      setDskLayers((prev) => prev.map((l) => (l.id === "scoreboard" || l.id === "lower_third" ? { ...l, visible: true } : l)));
                      showToast("■ ФИНАЛ МАТЧА", "Таймер и запись остановлены");
                    } else if (macro === "timeout") {
                      setClockRunning(false);
                      setPgmSlot(1);
                      emitScoreUpdate({ clock_running: false });
                      emitWS("scene.switch", { scene_id: "cam1_main", transition: "CUT", dur_ms: 0 }, "scene");
                      setDskLayers((prev) => prev.map((l) => (l.id === "lower_third" || l.id === "scoreboard" ? { ...l, visible: true } : l)));
                      showToast("⏱ ТАЙМ-АУТ", "Пауза таймера · КАМ 1 + титр");
                    } else if (macro === "second_half") {
                      setPeriod(2);
                      setHomeFouls(0);
                      setAwayFouls(0);
                      setClockSec(0);
                      setCleanFeedActive(false);
                      setClockRunning(true);
                      setDskLayers((prev) => prev.map((l) => (l.id === "scoreboard" ? { ...l, visible: true } : l)));
                      emitScoreUpdate({ period: 2, clock_sec: 0, clock_running: true, home_fouls: 0, away_fouls: 0 });
                      showToast("2-й ТАЙМ", "Период 2 · Фолы сброшены · Таймер старт");
                    } else if (macro === "emergency") {
                      setClockRunning(false);
                      setPgmSlot(1);
                      setCleanFeedActive(false);
                      emitScoreUpdate({ clock_running: false });
                      emitWS("scene.switch", { scene_id: "cam1_main", transition: "CUT", dur_ms: 0 }, "scene");
                      setDskLayers((prev) =>
                        prev.map((l) =>
                          l.id === "logo" || l.id === "lower_third"
                            ? { ...l, visible: true }
                            : l.id === "pip" || l.id === "telestration"
                            ? { ...l, visible: false }
                            : l
                        )
                      );
                      showToast("🚨 ПАУЗА ЭФИРА", "Безопасный общий план КАМ 1 + логотип");
                    }
                  }}
                  onCameraParamChange={(slot: number, param: ControlWheelParam, value: number) => {
                    setCameraControls((prev) => ({
                      ...prev,
                      [slot]: {
                        ...(prev[slot] ?? DEFAULT_CAMERA_CONTROLS),
                        [param]: value,
                      },
                    }));
                    emitWS("camera.control", { slot, param, value }, "tally");
                  }}
                  onResetCameraControls={(slot: number) => {
                    setCameraControls((prev) => ({
                      ...prev,
                      [slot]: { ...DEFAULT_CAMERA_CONTROLS },
                    }));
                    emitWS("camera.control", { slot, param: "zoom", value: 1.0 }, "tally");
                  }}
                  onSendCue={(slot: number, text: string) => {
                    emitWS("camera.cue", { slot, text, severity: "info", duration_ms: 4000 }, "tally");
                    showToast(`CUE → КАМ ${slot}`, `Подсказка оператору: «${text}»`);
                  }}
                  onGoalReplay={(windowSec, aspect, autoScore) => {
                    let nextHome = homeScore;
                    if (autoScore) {
                      nextHome = homeScore + 1;
                      setHomeScore(nextHome);
                      emitScoreUpdate({ home: nextHome });
                    }
                    showToast("⚡ ГОЛ · ПОВТОР", `КАМ ${pgmSlot} · ${windowSec} сек · ${aspect}`);
                    const clk = fmtClock(clockSec);
                    setEvents((prev) => [{ tag: "GOAL", label: "ГОЛ", clock: clk, period, cam: pgmSlot }, ...prev]);
                    emitWS("event.mark", { match_id: matchId, tag: "GOAL", slot: pgmSlot, clock: clk, clock_sec: clockSec, period, consent_verified: consentInfo.verified, public_export_allowed: false, source: "manual" }, "replay");
                    emitWS("replay.trigger", { slot: pgmSlot, window_sec: windowSec, aspect, tag: "GOAL", auto_export_clip: true }, "replay");
                  }}
                  onAdjScore={(side, delta) => {
                    if (side === "home") {
                      const next = Math.max(0, homeScore + delta);
                      setHomeScore(next);
                      emitScoreUpdate({ home: next });
                    } else {
                      const next = Math.max(0, awayScore + delta);
                      setAwayScore(next);
                      emitScoreUpdate({ away: next });
                    }
                  }}
                  onAdjFoul={(side, delta) => {
                    if (side === "home") {
                      const next = Math.max(0, homeFouls + delta);
                      setHomeFouls(next);
                      emitScoreUpdate({ home_fouls: next });
                    } else {
                      const next = Math.max(0, awayFouls + delta);
                      setAwayFouls(next);
                      emitScoreUpdate({ away_fouls: next });
                    }
                  }}
                  onTeamNamesChange={(h, a) => {
                    setHomeName(h);
                    setAwayName(a);
                    emitScoreUpdate({ home_name: h || "ДОМ", away_name: a || "ГОСТИ" });
                  }}
                  onExportSummary={() => {
                    const summary = {
                      match_id: matchId,
                      exported_at: new Date().toISOString(),
                      score: {
                        home_name: homeName,
                        away_name: awayName,
                        home: homeScore,
                        away: awayScore,
                        home_fouls: homeFouls,
                        away_fouls: awayFouls,
                        period,
                        clock_sec: clockSec,
                      },
                      consent_verified: consentInfo.verified,
                      public_export_allowed: consentInfo.verified,
                      events,
                    };
                    const blob = new Blob([JSON.stringify(summary, null, 2)], { type: "application/json" });
                    const url = URL.createObjectURL(blob);
                    const a = document.createElement("a");
                    a.href = url;
                    a.download = `${matchId}_summary.json`;
                    a.click();
                    URL.revokeObjectURL(url);
                    showToast("📦 ИТОГИ МАТЧА", `Сохранён ${matchId}_summary.json`);
                  }}
                  onToggleClock={() => {
                    const next = !clockRunning;
                    setClockRunning(next);
                    emitScoreUpdate({ clock_running: next });
                  }}
                  onAddMarker={(tag) => {
                    const labels = { GOAL: "ГОЛ", FOUL: "ФОЛ", SAVE: "СЕЙВ", TIMEOUT: "ТАЙМ-АУТ" };
                    const clk = fmtClock(clockSec);
                    setEvents((prev) => [{ tag, label: labels[tag], clock: clk, period, cam: pgmSlot }, ...prev]);
                    emitWS("event.mark", { match_id: matchId, tag, slot: pgmSlot, clock: clk, clock_sec: clockSec, period, consent_verified: consentInfo.verified, public_export_allowed: false, source: "manual" }, "replay");
                  }}
                  onShowToast={showToast}
                />
              ) : (
                <>
                  <SwitcherView
                cams={cams}
                pvwSlot={pvwSlot}
                pgmSlot={pgmSlot}
                oledLock={oledLock}
                ducking={ducking}
                homeName={homeName}
                awayName={awayName}
                homeScore={homeScore}
                awayScore={awayScore}
                homeFouls={homeFouls}
                awayFouls={awayFouls}
                period={period}
                clockSec={clockSec}
                clockRunning={clockRunning}
                replayStatusText={replayStatusText}
                toast={toast}
                failoverBanner={failoverBanner}
                events={events}
                whepStreams={whepStreams}
                onSelectPvw={(slot) => {
                  const cam = cams.find((c) => c.id === slot);
                  if (!cam || cam.offline) return;
                  const oldPvw = pvwSlot;
                  setPvwSlot(slot);
                  if (oldPvw !== slot && oldPvw !== pgmSlot) {
                    emitWS("tally.set", { slot: oldPvw, state: "OFF", lock_oled: oledLock }, "tally");
                  }
                  emitWS("tally.set", { slot, state: "PVW", lock_oled: oledLock }, "tally");
                }}
                onTransition={(mode) => {
                  const target = cams.find((c) => c.id === pvwSlot);
                  if (!target || target.offline) return;
                  const oldPgm = pgmSlot;
                  const newPgm = pvwSlot;
                  const nextPvw = oldPgm === newPgm ? (newPgm % 4) + 1 : oldPgm;
                  setPgmSlot(newPgm);
                  setPvwSlot(nextPvw);
                  emitWS("scene.switch", { scene_id: `cam${newPgm}_main`, transition: mode, dur_ms: mode === "MIX" ? 500 : 0 }, "scene");
                  if (oldPgm !== newPgm) {
                    emitWS("tally.set", { slot: oldPgm, state: nextPvw === oldPgm ? "PVW" : "OFF", lock_oled: oledLock }, "tally");
                  }
                  emitWS("tally.set", { slot: newPgm, state: "PGM", lock_oled: oledLock }, "tally");
                }}
                onToggleOledLock={() => {
                  const next = !oledLock;
                  setOledLock(next);
                  emitWS("tally.set", { slot: pgmSlot, state: "PGM", lock_oled: next }, "tally");
                }}
                onGoalReplay={(windowSec, aspect, autoScore) => {
                  let nextHome = homeScore;
                  if (autoScore) {
                    nextHome = homeScore + 1;
                    setHomeScore(nextHome);
                    emitScoreUpdate({ home: nextHome });
                  }
                  showToast("⚡ ГОЛ · ПОВТОР", `КАМ ${pgmSlot} · ${windowSec} сек · ${aspect}`);
                  const clk = fmtClock(clockSec);
                  setEvents((prev) => [{ tag: "GOAL", label: "ГОЛ", clock: clk, period, cam: pgmSlot }, ...prev]);
                  emitWS("event.mark", { match_id: matchId, tag: "GOAL", slot: pgmSlot, clock: clk, clock_sec: clockSec, period, consent_verified: consentInfo.verified, public_export_allowed: false, source: "manual" }, "replay");
                  emitWS("replay.trigger", { slot: pgmSlot, window_sec: windowSec, aspect, tag: "GOAL", auto_export_clip: true }, "replay");
                }}
                onAddMarker={(tag) => {
                  const labels = { GOAL: "ГОЛ", FOUL: "ФОЛ", SAVE: "СЕЙВ", TIMEOUT: "ТАЙМ-АУТ" };
                  const clk = fmtClock(clockSec);
                  setEvents((prev) => [{ tag, label: labels[tag], clock: clk, period, cam: pgmSlot }, ...prev]);
                  emitWS("event.mark", { match_id: matchId, tag, slot: pgmSlot, clock: clk, clock_sec: clockSec, period, consent_verified: consentInfo.verified, public_export_allowed: false, source: "manual" }, "replay");
                }}
                onTeamNamesChange={(h, a) => {
                  setHomeName(h);
                  setAwayName(a);
                  emitScoreUpdate({ home_name: h || "ДОМ", away_name: a || "ГОСТИ" });
                }}
                onAdjScore={(side, delta) => {
                  if (side === "home") {
                    const next = Math.max(0, homeScore + delta);
                    setHomeScore(next);
                    emitScoreUpdate({ home: next });
                  } else {
                    const next = Math.max(0, awayScore + delta);
                    setAwayScore(next);
                    emitScoreUpdate({ away: next });
                  }
                }}
                onAdjFoul={(side, delta) => {
                  if (side === "home") {
                    const next = Math.max(0, homeFouls + delta);
                    setHomeFouls(next);
                    emitScoreUpdate({ home_fouls: next });
                  } else {
                    const next = Math.max(0, awayFouls + delta);
                    setAwayFouls(next);
                    emitScoreUpdate({ away_fouls: next });
                  }
                }}
                onTogglePeriod={() => {
                  const next = period === 1 ? 2 : 1;
                  setPeriod(next);
                  emitScoreUpdate({ period: next });
                }}
                onToggleClock={() => {
                  const next = !clockRunning;
                  setClockRunning(next);
                  emitScoreUpdate({ clock_running: next });
                }}
                onResetClock={() => {
                  setClockRunning(false);
                  setClockSec(0);
                  emitScoreUpdate({ clock_sec: 0, clock_running: false });
                }}
                onClearTimeline={() => setEvents([])}
                onShowToast={showToast}
              />

              <AudioMixerPanel
                channels={mixer}
                pgmSlot={pgmSlot}
                afv2={afv2}
                ducking={ducking}
                whepStreams={whepStreams}
                onGainChange={(id, gain) => setMixer((prev) => prev.map((c) => (c.id === id ? { ...c, gain } : c)))}
                onToggleMute={(id) => setMixer((prev) => prev.map((c) => (c.id === id ? { ...c, mute: !c.mute } : c)))}
                onDelayChange={(id, delayMs) => setMixer((prev) => prev.map((c) => (c.id === id ? { ...c, delayMs } : c)))}
                onToggleAfv2={() => setAfv2((v) => !v)}
                onToggleDucking={() => setDucking((v) => !v)}
              />

              <StudioProDock
                pvwSlot={pvwSlot}
                pgmSlot={pgmSlot}
                cameraControls={cameraControls}
                dskLayers={dskLayers}
                cleanFeedActive={cleanFeedActive}
                lastHotkey={lastHotkey}
                onCameraParamChange={(slot: number, param: ControlWheelParam, value: number) => {
                  setCameraControls((prev) => ({
                    ...prev,
                    [slot]: {
                      ...(prev[slot] ?? DEFAULT_CAMERA_CONTROLS),
                      [param]: value,
                    },
                  }));
                }}
                onResetCameraControls={(slot: number) => {
                  setCameraControls((prev) => ({
                    ...prev,
                    [slot]: { ...DEFAULT_CAMERA_CONTROLS },
                  }));
                }}
                onToggleDskLayer={(id) => {
                  setDskLayers((prev) =>
                    prev.map((layer) => (layer.id === id ? { ...layer, visible: !layer.visible } : layer))
                  );
                }}
                onToggleCleanFeed={() => setCleanFeedActive((prev) => !prev)}
              />
                </>
              )}
            </>
          )}

          {tab === "wizard" && (
            <SetupWizardView cams={cams} token={token} apiBase={apiBase} onShowToast={showToast} />
          )}

          {tab === "replay" && (
            <ReplayBufferView
              token={token}
              apiBase={apiBase}
              pgmSlot={pgmSlot}
              replayStatusText={replayStatusText}
              onTriggerReplay={(slot, windowSec, aspect, tag) => {
                emitWS("replay.trigger", { slot, window_sec: windowSec, aspect, tag, auto_export_clip: true }, "replay");
              }}
            />
          )}

          {tab === "ocr" && (
            <OcrConfirmView
              pendingOcr={pendingOcr}
              homeName={homeName}
              awayName={awayName}
              onSimulateLowConf={() => {
                const payload: ScoreUpdatePayload = {
                  home_name: homeName,
                  away_name: awayName,
                  home: homeScore + 1,
                  away: awayScore,
                  clock: fmtClock(clockSec),
                  clock_sec: clockSec,
                  source: "ocr",
                  conf: 0.78,
                };
                emitWS("score.update", payload, "score");
                if (!wsOnline) setPendingOcr(payload);
              }}
              onConfirm={(p) => {
                setHomeScore(p.home);
                setAwayScore(p.away);
                if (typeof p.clock_sec === "number") setClockSec(p.clock_sec);
                setPendingOcr(null);
                emitScoreUpdate({
                  home: p.home,
                  away: p.away,
                  clock_sec: p.clock_sec ?? clockSec,
                  source: "ocr",
                  conf: 1.0,
                  confirmed: true,
                });
              }}
              onReject={() => setPendingOcr(null)}
            />
          )}

          {tab === "modules" && (
            <SidelineAndConsentView
              cam={cams[0]}
              matchId={matchId}
              token={token}
              apiBase={apiBase}
              onConsentSummaryChange={(verified, active, total) => setConsentInfo({ verified, active, total })}
              onShowToast={showToast}
            />
          )}
        </div>

        {showLogDrawer && (
          <LogDrawer
            entries={logs}
            onClear={() => setLogs([])}
            onCopyLast={() => {
              if (logs[0] && navigator.clipboard) {
                navigator.clipboard.writeText(logs[0].json).catch(() => {});
              }
            }}
          />
        )}
      </div>

      {showPgmOutModal && (
        <div
          style={{
            position: "fixed",
            inset: 0,
            background: "rgba(2,6,23,0.78)",
            display: "flex",
            alignItems: "center",
            justifyContent: "center",
            zIndex: 120,
            padding: 16,
          }}
        >
          <div className="card" style={{ width: 480, maxWidth: "100%", padding: 16, display: "flex", flexDirection: "column", gap: 10 }}>
            <div style={{ display: "flex", justifyContent: "space-between", alignItems: "center" }}>
              <strong style={{ fontSize: 13 }}>📡 Выходной PGM-стример (Stage 2 · LGPL FFmpeg)</strong>
              <button className="btn-sm" onClick={() => setShowPgmOutModal(false)}>×</button>
            </div>
            <label style={{ fontSize: 11, color: "#94a3b8" }}>
              Площадка 1 (RTMP / RTMPS / SRT):
              <input
                value={pgmOutUrl1}
                onChange={(e) => setPgmOutUrl1(e.target.value)}
                style={{ width: "100%", marginTop: 4, padding: 6, background: "#020617", color: "#fff", border: "1px solid #334155", borderRadius: 6 }}
              />
            </label>
            <label style={{ fontSize: 11, color: "#94a3b8" }}>
              Площадка 2 (опционально):
              <input
                value={pgmOutUrl2}
                onChange={(e) => setPgmOutUrl2(e.target.value)}
                placeholder="rtmp://... или srt://..."
                style={{ width: "100%", marginTop: 4, padding: 6, background: "#020617", color: "#fff", border: "1px solid #334155", borderRadius: 6 }}
              />
            </label>
            <div style={{ fontSize: 10, color: "#94a3b8" }}>
              Аудиомикшер ({mixer.filter((m) => !m.mute).length} активных каналов, AFV2: {afv2 ? "ВКЛ" : "ВЫКЛ"}, Дакинг: {ducking ? "ВКЛ" : "ВЫКЛ"})
            </div>
            <div style={{ display: "flex", gap: 8, justifyContent: "flex-end" }}>
              <button
                className="btn-sm"
                style={{ background: pgmOutRunning ? "#b91c1c" : "#15803d", borderColor: "#4ade80", color: "#fff" }}
                onClick={async () => {
                  if (!token) {
                    showToast("PGM Out", "Сначала укажите токен Control Plane");
                    return;
                  }
                  if (pgmOutRunning) {
                    await fetch(`${apiBase}/api/pgm/output/stop`, {
                      method: "POST",
                      headers: { Authorization: `Bearer ${token}` },
                    });
                    setPgmOutRunning(false);
                    showToast("📡 ЭФИР ОСТАНОВЛЕН", "PGM Output остановлен");
                  } else {
                    const destinations = [
                      { name: "Primary", url: pgmOutUrl1.trim(), enabled: Boolean(pgmOutUrl1.trim()) },
                      { name: "Secondary", url: pgmOutUrl2.trim(), enabled: Boolean(pgmOutUrl2.trim()) },
                    ].filter((d) => d.enabled);
                    const audio_channels = mixer.slice(0, 4).map((m, i) => ({
                      slot: i + 1,
                      gain_pct: m.gain,
                      mute: m.mute,
                      delay_ms: m.delayMs,
                    }));
                    const res = await fetch(`${apiBase}/api/pgm/output/start`, {
                      method: "POST",
                      headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json" },
                      body: JSON.stringify({ destinations, audio_channels, ducking, dry_run: false }),
                    });
                    if (res.ok) {
                      setPgmOutRunning(true);
                      showToast("📡 ЭФИР ЗАПУЩЕН", `Потоков: ${destinations.length}`);
                    } else {
                      const err = await res.json().catch(() => ({}));
                      showToast("Ошибка PGM Out", String(err.detail || res.status));
                    }
                  }
                }}
              >
                {pgmOutRunning ? "■ Остановить эфир" : "▶ Запустить PGM Out"}
              </button>
            </div>
          </div>
        </div>
      )}

      {/* Fixed bottom tab bar on phones (<=599px) for one-handed navigation */}
      <nav className="mobile-bottom-nav" aria-label="Мобильная навигация">
        {(
          [
            ["switcher", "🎛", "Пульт"],
            ["wizard", "📲", "QR"],
            ["replay", "⏪", "Повтор"],
            ["ocr", "🔢", "OCR"],
            ["modules", "🛡", "Права"],
          ] as [StudioTab, string, string][]
        ).map(([id, icon, label]) => (
          <button
            key={id}
            className={tab === id ? "active" : undefined}
            onClick={() => setTab(id)}
          >
            <span style={{ fontSize: 16 }}>{icon}</span>
            <span>{label}</span>
          </button>
        ))}
      </nav>
    </>
  );
}
