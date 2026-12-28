import { useEffect, useRef, useState } from "react";
import { StreamAudioMeter } from "../../services/audioMeter";
import { UvcCameraSourceAdapter } from "../../services/sourceAdapter";
import type { CameraSlotState, MatchEventItem } from "../../types/studio";
import { CourtCanvas } from "../CourtCanvas";
import {
  DEFAULT_CAMERA_CONTROLS,
  type CameraControlValues,
  type ControlWheelParam,
  type DskLayerState,
} from "../StudioProDock/StudioProDock";

interface MediaSlotAsset {
  slot: 5 | 6;
  name: string;
  url: string;
  kind: "video" | "image" | "uvc";
  stream?: MediaStream | null;
}

interface OperatorViewProps {
  cams: CameraSlotState[];
  pvwSlot: number;
  pgmSlot: number;
  canUndoCut: boolean;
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
  recording: boolean;
  toast: { title: string; sub: string } | null;
  failoverBanner: string | null;
  whepStreams: Record<number, MediaStream | null>;
  dskLayers: DskLayerState[];
  cleanFeedActive: boolean;
  cameraControls: Record<number, CameraControlValues>;
  lastHotkey: string | null;
  safeMode: boolean;
  events: MatchEventItem[];
  apiBase: string;
  token: string;
  onSelectPvw: (slot: number) => void;
  onTransition: (mode: "CUT" | "MIX") => void;
  onUndoCut: () => void;
  onToggleDskLayer: (id: DskLayerState["id"]) => void;
  onToggleCleanFeed: () => void;
  onToggleRecording: () => void;
  onRunMacro: (macro: "start_half" | "halftime" | "final" | "timeout" | "second_half" | "emergency") => void;
  onCameraParamChange: (slot: number, param: ControlWheelParam, value: number) => void;
  onResetCameraControls: (slot: number) => void;
  onSendCue: (slot: number, text: string) => void;
  onGoalReplay: (windowSec: number, aspect: "16:9" | "9:16", autoScore: boolean) => void;
  onAdjScore: (side: "home" | "away", delta: number) => void;
  onAdjFoul: (side: "home" | "away", delta: number) => void;
  onTeamNamesChange: (home: string, away: string) => void;
  onExportSummary: () => void;
  onToggleClock: () => void;
  onAddMarker: (tag: "GOAL" | "FOUL" | "SAVE" | "TIMEOUT") => void;
  onShowToast: (title: string, sub: string) => void;
}

function fmtClock(sec: number): string {
  const s = Math.max(0, Math.floor(sec));
  return `${String(Math.floor(s / 60)).padStart(2, "0")}:${String(s % 60).padStart(2, "0")}`;
}

const PARAM_META: Record<
  ControlWheelParam,
  { label: string; min: number; max: number; step: number; unit: string }
> = {
  zoom: { label: "ZOOM", min: 1.0, max: 5.0, step: 0.1, unit: "×" },
  focus: { label: "FOCUS", min: 0, max: 100, step: 1, unit: "%" },
  iso: { label: "ISO", min: 50, max: 3200, step: 50, unit: "" },
  ev: { label: "EV", min: -2.0, max: 2.0, step: 0.1, unit: "" },
  wb: { label: "WB", min: 2800, max: 7500, step: 100, unit: "K" },
};

export function OperatorView(props: OperatorViewProps) {
  const [tBar, setTBar] = useState(0);
  const [mixProgress, setMixProgress] = useState(0); // 0..100 visual crossfade
  const [stingerFlash, setStingerFlash] = useState(false);
  const [showWheelDrawer, setShowWheelDrawer] = useState(false);
  const [showTitleEditor, setShowTitleEditor] = useState(false);
  const [showSocialEditor, setShowSocialEditor] = useState(false);
  const [socialActive, setSocialActive] = useState(false);
  const [socialAuthor, setSocialAuthor] = useState("@fan_futsal");
  const [socialText, setSocialText] = useState("Отличный сейв вратаря! Ждём гол!");
  const [splitMode, setSplitMode] = useState(false);
  const [logoRotation, setLogoRotation] = useState(false);
  const [logoIdx, setLogoIdx] = useState(0);
  const [selectedEvent, setSelectedEvent] = useState<MatchEventItem | null>(null);
  const [selectedClipUrl, setSelectedClipUrl] = useState<string | null>(null);
  const [replayRate, setReplayRate] = useState<0.5 | 1>(0.5);
  const [programReplay, setProgramReplay] = useState<{ url: string; rate: 0.5 | 1; label: string } | null>(null);
  const [pflSlot, setPflSlot] = useState<number | null>(null);
  const [lastCue, setLastCue] = useState<string | null>(null);
  const [lowerTitle, setLowerTitle] = useState<string>(() => {
    try {
      return window.localStorage.getItem("mixcam_lower_title") || `${props.homeName} — ${props.awayName}`;
    } catch {
      return `${props.homeName} — ${props.awayName}`;
    }
  });
  const [lowerSubtitle, setLowerSubtitle] = useState<string>(() => {
    try {
      return window.localStorage.getItem("mixcam_lower_subtitle") || "Прямой эфир · MixStudio v1.5";
    } catch {
      return "Прямой эфир · MixStudio v1.5";
    }
  });
  const [customLogoDataUrl, setCustomLogoDataUrl] = useState<string | null>(() => {
    try {
      return window.localStorage.getItem("mixcam_custom_logo");
    } catch {
      return null;
    }
  });
  const [dskOffsets, setDskOffsets] = useState<Record<"logo" | "lower_third" | "pip", { x: number; y: number }>>(() => {
    try {
      const raw = window.localStorage.getItem("mixcam_dsk_offsets");
      if (raw) return JSON.parse(raw);
    } catch {
      // ignore
    }
    return { logo: { x: 0, y: 0 }, lower_third: { x: 0, y: 0 }, pip: { x: 0, y: 0 } };
  });
  const [socialQueue, setSocialQueue] = useState<Array<{ author: string; text: string }>>([
    { author: "@fan_futsal", text: "Отличный сейв вратаря! Ждём гол!" },
    { author: "@coach_tv", text: "Какой темп во втором тайме!" },
  ]);

  const startDskDrag = (key: "logo" | "lower_third" | "pip", e: React.PointerEvent) => {
    if (telestrationOn) return;
    e.stopPropagation();
    const startX = e.clientX;
    const startY = e.clientY;
    const orig = dskOffsets[key];
    const onMove = (ev: PointerEvent) => {
      const next = {
        ...dskOffsets,
        [key]: { x: Math.round(orig.x + (ev.clientX - startX)), y: Math.round(orig.y + (ev.clientY - startY)) },
      };
      setDskOffsets(next);
    };
    const onUp = (ev: PointerEvent) => {
      window.removeEventListener("pointermove", onMove);
      window.removeEventListener("pointerup", onUp);
      const finalOffsets = {
        ...dskOffsets,
        [key]: { x: Math.round(orig.x + (ev.clientX - startX)), y: Math.round(orig.y + (ev.clientY - startY)) },
      };
      setDskOffsets(finalOffsets);
      try {
        window.localStorage.setItem("mixcam_dsk_offsets", JSON.stringify(finalOffsets));
      } catch {
        // ignore
      }
    };
    window.addEventListener("pointermove", onMove);
    window.addEventListener("pointerup", onUp);
  };
  const metersRef = useRef<Record<number, StreamAudioMeter>>({});
  const uvcAdaptersRef = useRef<Partial<Record<5 | 6, UvcCameraSourceAdapter>>>({});
  const pgmReplayVideoRef = useRef<HTMLVideoElement | null>(null);
  const [activeParam, setActiveParam] = useState<ControlWheelParam>("zoom");
  const [vuTick, setVuTick] = useState(0);
  const [rttHistory, setRttHistory] = useState<number[]>([]);
  const [pttActive, setPttActive] = useState(false);
  const pttStreamRef = useRef<MediaStream | null>(null);
  const pttRecorderRef = useRef<MediaRecorder | null>(null);
  const pttChunksRef = useRef<Blob[]>([]);
  const [showScopes, setShowScopes] = useState(false);
  const [scopeMode, setScopeMode] = useState<"hist" | "peak" | "false">("hist");
  const scopeOverlayRef = useRef<HTMLCanvasElement | null>(null);
  const [lumaBins, setLumaBins] = useState<number[]>(() => new Array(16).fill(0));
  const [overexposedPct, setOverexposedPct] = useState(0);
  const pvwStageRef = useRef<HTMLDivElement | null>(null);
  const [stingerVideoUrl, setStingerVideoUrl] = useState<string | null>(null);
  const [playerNum, setPlayerNum] = useState("10");
  const [playerName, setPlayerName] = useState("Иванов А.");
  const [playerRole, setPlayerRole] = useState("Нападающий");
  const [mediaAssets, setMediaAssets] = useState<Partial<Record<5 | 6, MediaSlotAsset>>>({});
  const fileInput5Ref = useRef<HTMLInputElement | null>(null);
  const fileInput6Ref = useRef<HTMLInputElement | null>(null);
  const drawCanvasRef = useRef<HTMLCanvasElement | null>(null);
  const drawingRef = useRef(false);
  const drawStartRef = useRef<{ x: number; y: number } | null>(null);
  const drawSnapshotRef = useRef<ImageData | null>(null);
  const drawHistoryRef = useRef<ImageData[]>([]);
  const [drawTool, setDrawTool] = useState<"line" | "arrow" | "circle">("line");
  const [drawColor, setDrawColor] = useState<"#facc15" | "#ef4444" | "#38bdf8">("#facc15");
  const [customScenes, setCustomScenes] = useState<
    Array<{
      id: string;
      label: string;
      split: boolean;
      clean: boolean;
      layers: Partial<Record<DskLayerState["id"], boolean>>;
    }>
  >(() => {
    try {
      const raw = window.localStorage.getItem("mixcam_custom_scenes");
      return raw ? JSON.parse(raw) : [];
    } catch {
      return [];
    }
  });

  const SPONSOR_LOGOS = ["MIXCAM HD", "СПОНСОР А", "СПОНСОР Б"];
  const TEAM_PRESETS: [string, string][] = [
    ["МИКА", "АРСЕНАЛ"],
    ["ТОРПЕДО", "СПАРТАК"],
    ["АКАДЕМИЯ", "ЮНИОР"],
  ];

  useEffect(() => {
    if (!logoRotation) {
      setLogoIdx(0);
      return;
    }
    const id = window.setInterval(() => setLogoIdx((i) => (i + 1) % SPONSOR_LOGOS.length), 6000);
    return () => window.clearInterval(id);
  }, [logoRotation]);

  useEffect(() => {
    setLowerTitle(`${props.homeName} — ${props.awayName}`);
  }, [props.homeName, props.awayName]);

  useEffect(() => {
    const id = window.setInterval(() => setVuTick((n) => (n + 1) % 1000), 320);
    return () => window.clearInterval(id);
  }, []);

  useEffect(() => {
    const id = window.setInterval(() => {
      const activeCam = props.cams.find((c) => c.id === props.pvwSlot) ?? props.cams[0];
      if (!activeCam) return;
      setRttHistory((prev) => [...prev.slice(-19), Math.max(0, Math.round(activeCam.rtt))]);
    }, 2000);
    return () => window.clearInterval(id);
  }, [props.cams, props.pvwSlot]);

  useEffect(() => {
    if (!showScopes) return;
    const offscreen = document.createElement("canvas");
    offscreen.width = 64;
    offscreen.height = 36;
    const ctx = offscreen.getContext("2d", { willReadFrequently: true });
    if (!ctx) return;
    const id = window.setInterval(() => {
      const stage = pvwStageRef.current;
      if (!stage) return;
      const source = stage.querySelector("video, canvas") as HTMLVideoElement | HTMLCanvasElement | null;
      if (!source) return;
      try {
        ctx.drawImage(source, 0, 0, 64, 36);
        const img = ctx.getImageData(0, 0, 64, 36);
        const data = img.data;
        const bins = new Array(16).fill(0);
        let zebraCount = 0;
        const total = 64 * 36;
        for (let i = 0; i < data.length; i += 4) {
          const luma = 0.299 * data[i] + 0.587 * data[i + 1] + 0.114 * data[i + 2];
          bins[Math.min(15, Math.floor(luma / 16))] += 1;
          if (luma >= 235) zebraCount += 1;
        }
        const maxBin = Math.max(1, ...bins);
        setLumaBins(bins.map((b) => Math.round((b / maxBin) * 100)));
        setOverexposedPct(Math.round((zebraCount / total) * 100));

        const ov = scopeOverlayRef.current;
        const octx = ov?.getContext("2d");
        if (ov && octx) {
          if (scopeMode === "hist") {
            octx.clearRect(0, 0, ov.width, ov.height);
          } else {
            const out = octx.createImageData(64, 36);
            const od = out.data;
            for (let y = 0; y < 36; y++) {
              for (let x = 0; x < 64; x++) {
                const idx = (y * 64 + x) * 4;
                const l = 0.299 * data[idx] + 0.587 * data[idx + 1] + 0.114 * data[idx + 2];
                if (scopeMode === "false") {
                  let r = 0, g = 0, b = 0;
                  if (l < 35) { r = 128; b = 255; }
                  else if (l < 95) { b = 220; g = 90; }
                  else if (l < 155) { g = 200; }
                  else if (l < 210) { r = 250; g = 200; }
                  else { r = 255; }
                  od[idx] = r; od[idx + 1] = g; od[idx + 2] = b; od[idx + 3] = 150;
                } else {
                  // Focus Peaking (simple Sobel-like luminance gradient)
                  const rIdx = (y * 64 + Math.min(63, x + 1)) * 4;
                  const bIdx = (Math.min(35, y + 1) * 64 + x) * 4;
                  const lr = 0.299 * data[rIdx] + 0.587 * data[rIdx + 1] + 0.114 * data[rIdx + 2];
                  const lb = 0.299 * data[bIdx] + 0.587 * data[bIdx + 1] + 0.114 * data[bIdx + 2];
                  const edge = Math.abs(l - lr) + Math.abs(l - lb);
                  if (edge > 28) {
                    od[idx] = 0; od[idx + 1] = 255; od[idx + 2] = 120; od[idx + 3] = 230;
                  } else {
                    od[idx + 3] = 0;
                  }
                }
              }
            }
            octx.putImageData(out, 0, 0);
          }
        }
      } catch {
        // Ignore cross-origin tainted frame
      }
    }, 350);
    return () => window.clearInterval(id);
  }, [showScopes, scopeMode]);

  useEffect(() => {
    return () => {
      Object.values(mediaAssets).forEach((asset) => {
        if (asset) URL.revokeObjectURL(asset.url);
      });
    };
  }, []);

  useEffect(() => {
    try {
      window.localStorage.setItem("mixcam_lower_title", lowerTitle);
      window.localStorage.setItem("mixcam_lower_subtitle", lowerSubtitle);
    } catch {
      // ignore storage errors
    }
  }, [lowerTitle, lowerSubtitle]);

  useEffect(() => {
    [1, 2, 3, 4].forEach((slot) => {
      if (!metersRef.current[slot]) {
        metersRef.current[slot] = new StreamAudioMeter();
      }
      metersRef.current[slot].attach(props.whepStreams[slot] ?? null);
      metersRef.current[slot].setPfl(pflSlot === slot);
    });
  }, [props.whepStreams, pflSlot]);

  useEffect(() => {
    return () => {
      Object.values(metersRef.current).forEach((m) => m.detach());
    };
  }, []);

  useEffect(() => {
    if (pgmReplayVideoRef.current && programReplay) {
      pgmReplayVideoRef.current.playbackRate = programReplay.rate;
    }
  }, [programReplay]);

  const getHealthClass = (cam: CameraSlotState) => {
    if (cam.offline) return "err";
    if (cam.temp >= 40 || cam.fps < 55 || cam.bat <= 20) return "warn";
    return "ok";
  };

  const getVuPct = (cam: CameraSlotState) => {
    if (cam.offline) return 0;
    const real = metersRef.current[cam.id]?.readLevelPct();
    if (real !== null && real !== undefined) return real;
    const base = cam.id === props.pgmSlot ? 62 : cam.id === 4 ? 70 : 38;
    const wave = Math.sin((vuTick + cam.id * 3) * 0.9) * 18 + Math.cos((vuTick + cam.id) * 0.5) * 10;
    return Math.max(8, Math.min(96, Math.round(base + wave)));
  };

  const pvwCam = props.cams.find((c) => c.id === props.pvwSlot) ?? props.cams[0];
  const pgmCam = props.cams.find((c) => c.id === props.pgmSlot) ?? props.cams[1] ?? props.cams[0];
  const pvwMedia = props.pvwSlot === 5 || props.pvwSlot === 6 ? mediaAssets[props.pvwSlot] : undefined;
  const pgmMedia = props.pgmSlot === 5 || props.pgmSlot === 6 ? mediaAssets[props.pgmSlot] : undefined;

  const wheelValues = props.cameraControls[pvwCam.id] ?? DEFAULT_CAMERA_CONTROLS;
  const wheelMeta = PARAM_META[activeParam];

  const isLayerOn = (id: DskLayerState["id"]) =>
    !props.cleanFeedActive && Boolean(props.dskLayers.find((l) => l.id === id)?.visible);

  const telestrationOn = isLayerOn("telestration");
  const effectiveCrossfade = Math.max(tBar, mixProgress);

  const renderSlotFeed = (slot: number, cam: CameraSlotState, media: MediaSlotAsset | undefined, isMonitor: boolean) => {
    if (media) {
      if (media.kind === "uvc" && media.stream) {
        return (
          <video
            autoPlay
            muted
            playsInline
            ref={(el) => {
              if (el && el.srcObject !== media.stream) el.srcObject = media.stream ?? null;
            }}
            style={{ width: "100%", height: "100%", display: "block", objectFit: "cover" }}
          />
        );
      }
      if (media.kind === "video") {
        return (
          <video
            src={media.url}
            autoPlay
            loop
            muted
            playsInline
            style={{ width: "100%", height: "100%", display: "block", objectFit: "cover" }}
          />
        );
      }
      return (
        <img
          src={media.url}
          alt={media.name}
          style={{ width: "100%", height: "100%", display: "block", objectFit: "cover" }}
        />
      );
    }
    return (
      <CourtCanvas
        cam={cam}
        width={isMonitor ? 640 : 320}
        height={isMonitor ? 360 : 180}
        ducking={props.ducking}
        isMonitor={isMonitor}
        stream={props.whepStreams[slot] ?? null}
      />
    );
  };

  const handleLoadMedia = (slot: 5 | 6, file: File | null) => {
    if (!file) return;
    const prev = mediaAssets[slot];
    if (prev) URL.revokeObjectURL(prev.url);
    const kind: "video" | "image" = file.type.startsWith("video/") ? "video" : "image";
    const url = URL.createObjectURL(file);
    setMediaAssets((cur) => ({ ...cur, [slot]: { slot, name: file.name, url, kind } }));
    props.onShowToast(`СЛОТ ${slot}`, `Загружено: ${file.name}`);
  };

  const handleConnectUvc = async (slot: 5 | 6) => {
    try {
      const adapter = new UvcCameraSourceAdapter(slot, `UVC / HDMI (${slot})`);
      await adapter.connect();
      uvcAdaptersRef.current[slot] = adapter;
      setMediaAssets((cur) => ({
        ...cur,
        [slot]: { slot, name: `UVC / HDMI · К${slot}`, url: "", kind: "uvc", stream: adapter.getMediaStream() },
      }));
      props.onShowToast(`СЛОТ ${slot}`, "USB UVC / HDMI подключён");
    } catch (err) {
      props.onShowToast("UVC / HDMI", err instanceof Error ? err.message : "Камера/захват не найден");
    }
  };

  const handleClearMedia = (slot: 5 | 6) => {
    uvcAdaptersRef.current[slot]?.disconnect().catch(() => {});
    delete uvcAdaptersRef.current[slot];
    const prev = mediaAssets[slot];
    if (prev && prev.url) URL.revokeObjectURL(prev.url);
    setMediaAssets((cur) => {
      const next = { ...cur };
      delete next[slot];
      return next;
    });
  };

  const runAnimatedMix = () => {
    const start = performance.now();
    const dur = 480;
    const tick = (now: number) => {
      const pct = Math.min(100, Math.round(((now - start) / dur) * 100));
      setMixProgress(pct);
      if (pct < 100) {
        requestAnimationFrame(tick);
      } else {
        setMixProgress(0);
        props.onTransition("MIX");
      }
    };
    requestAnimationFrame(tick);
  };

  const triggerStinger = () => {
    setStingerFlash(true);
    runAnimatedMix();
    props.onShowToast("STINGER", `Переход на ${pvwMedia ? `МЕДИА ${pvwMedia.slot}` : pvwCam.label}`);
    window.setTimeout(() => setStingerFlash(false), 620);
  };

  const handleTBarChange = (val: number) => {
    setTBar(val);
    if (val >= 98) {
      props.onTransition("MIX");
      setTBar(0);
    }
  };

  const clearDrawing = () => {
    const canvas = drawCanvasRef.current;
    if (!canvas) return;
    drawHistoryRef.current = [];
    canvas.getContext("2d")?.clearRect(0, 0, canvas.width, canvas.height);
  };

  const undoDrawing = () => {
    const canvas = drawCanvasRef.current;
    if (!canvas) return;
    const ctx = canvas.getContext("2d");
    if (!ctx) return;
    const prev = drawHistoryRef.current.pop();
    if (prev) {
      ctx.putImageData(prev, 0, 0);
    } else {
      ctx.clearRect(0, 0, canvas.width, canvas.height);
    }
  };

  const handleDrawPointer = (
    e: React.PointerEvent<HTMLCanvasElement>,
    phase: "down" | "move" | "up"
  ) => {
    if (!telestrationOn) return;
    const canvas = drawCanvasRef.current;
    if (!canvas) return;
    const ctx = canvas.getContext("2d");
    if (!ctx) return;
    const rect = canvas.getBoundingClientRect();
    const x = ((e.clientX - rect.left) / rect.width) * canvas.width;
    const y = ((e.clientY - rect.top) / rect.height) * canvas.height;
    if (phase === "down") {
      drawingRef.current = true;
      drawStartRef.current = { x, y };
      const snap = ctx.getImageData(0, 0, canvas.width, canvas.height);
      drawSnapshotRef.current = snap;
      drawHistoryRef.current.push(snap);
      if (drawHistoryRef.current.length > 20) drawHistoryRef.current.shift();
      ctx.strokeStyle = drawColor;
      ctx.fillStyle = drawColor;
      ctx.lineWidth = 4;
      ctx.lineCap = "round";
      if (drawTool === "line") {
        ctx.beginPath();
        ctx.moveTo(x, y);
      }
    } else if (phase === "move" && drawingRef.current) {
      const start = drawStartRef.current;
      if (!start) return;
      if (drawTool === "line") {
        ctx.lineTo(x, y);
        ctx.stroke();
      } else if (drawSnapshotRef.current) {
        ctx.putImageData(drawSnapshotRef.current, 0, 0);
        ctx.strokeStyle = drawColor;
        ctx.fillStyle = drawColor;
        ctx.lineWidth = 4;
        ctx.lineCap = "round";
        if (drawTool === "arrow") {
          const headLen = 16;
          const angle = Math.atan2(y - start.y, x - start.x);
          ctx.beginPath();
          ctx.moveTo(start.x, start.y);
          ctx.lineTo(x, y);
          ctx.stroke();
          ctx.beginPath();
          ctx.moveTo(x, y);
          ctx.lineTo(x - headLen * Math.cos(angle - Math.PI / 6), y - headLen * Math.sin(angle - Math.PI / 6));
          ctx.lineTo(x - headLen * Math.cos(angle + Math.PI / 6), y - headLen * Math.sin(angle + Math.PI / 6));
          ctx.closePath();
          ctx.fill();
        } else if (drawTool === "circle") {
          const rx = Math.abs(x - start.x) / 2;
          const ry = Math.abs(y - start.y) / 2;
          const cx = (x + start.x) / 2;
          const cy = (y + start.y) / 2;
          ctx.beginPath();
          ctx.ellipse(cx, cy, Math.max(2, rx), Math.max(2, ry), 0, 0, Math.PI * 2);
          ctx.stroke();
        }
      }
    } else if (phase === "up") {
      drawingRef.current = false;
      drawStartRef.current = null;
      drawSnapshotRef.current = null;
    }
  };

  const foulBadge = (count: number) => {
    if (count >= 5) return { bg: "#dc2626", text: `Ф${count} 10м!` };
    if (count === 4) return { bg: "#ca8a04", text: `Ф${count}` };
    return null;
  };
  const homeFoulAlert = foulBadge(props.homeFouls);
  const awayFoulAlert = foulBadge(props.awayFouls);

  return (
    <div className="op-wings-shell">
      <input
        ref={fileInput5Ref}
        type="file"
        accept="video/*,image/*"
        style={{ display: "none" }}
        onChange={(e) => handleLoadMedia(5, e.target.files?.[0] ?? null)}
      />
      <input
        ref={fileInput6Ref}
        type="file"
        accept="video/*,image/*"
        style={{ display: "none" }}
        onChange={(e) => handleLoadMedia(6, e.target.files?.[0] ?? null)}
      />

      {/* LEFT THUMB WING: Safe Graphics (DSK) + Match Macros */}
      <aside className="op-wing op-wing-left" aria-label="Левая панель DSK и макросов">
        <div className="op-wing-title">DSK · СЛОИ</div>
        {(
          [
            ["scoreboard", "ТАБЛО"],
            ["logo", "ЛОГО"],
            ["lower_third", "ТИТР"],
            ["pip", "PiP"],
            ["telestration", "РИСОВАТЬ"],
          ] as [DskLayerState["id"], string][]
        ).map(([id, label]) => {
          const on = isLayerOn(id);
          return (
            <button
              key={id}
              className="op-wing-btn"
              style={{
                background: on ? "#15803d" : undefined,
                borderColor: on ? "#4ade80" : undefined,
                color: on ? "#fff" : undefined,
              }}
              onClick={() => props.onToggleDskLayer(id)}
            >
              {label}
            </button>
          );
        })}
        {telestrationOn && (
          <div style={{ display: "flex", flexDirection: "column", gap: 4, padding: 4, background: "#0f172a", borderRadius: 6, border: "1px solid #334155" }}>
            <div style={{ display: "flex", gap: 3 }}>
              {(
                [
                  ["line", "╱"],
                  ["arrow", "➜"],
                  ["circle", "○"],
                ] as const
              ).map(([tool, icon]) => (
                <button
                  key={tool}
                  className="btn-sm"
                  style={{
                    flex: 1,
                    padding: "2px 0",
                    fontSize: 11,
                    background: drawTool === tool ? "#0284c7" : "#1e293b",
                    borderColor: drawTool === tool ? "#38bdf8" : "#334155",
                  }}
                  onClick={() => setDrawTool(tool)}
                  title={tool === "line" ? "Линия" : tool === "arrow" ? "Стрелка" : "Круг"}
                >
                  {icon}
                </button>
              ))}
            </div>
            <div style={{ display: "flex", gap: 4, justifyContent: "center" }}>
              {(["#facc15", "#ef4444", "#38bdf8"] as const).map((col) => (
                <button
                  key={col}
                  onClick={() => setDrawColor(col)}
                  style={{
                    width: 16,
                    height: 16,
                    borderRadius: "50%",
                    background: col,
                    border: drawColor === col ? "2px solid #fff" : "1px solid #334155",
                    cursor: "pointer",
                    padding: 0,
                  }}
                  title="Цвет маркера"
                />
              ))}
            </div>
            <div style={{ display: "flex", gap: 3 }}>
              <button className="op-wing-btn" style={{ flex: 1, fontSize: 9.5, padding: "2px 0" }} onClick={undoDrawing}>
                ↶ Отм.
              </button>
              <button className="op-wing-btn" style={{ flex: 1, fontSize: 9.5, padding: "2px 0" }} onClick={clearDrawing}>
                Стереть
              </button>
            </div>
          </div>
        )}
        <button
          className="op-wing-btn"
          style={{
            background: props.cleanFeedActive ? "#b91c1c" : undefined,
            borderColor: props.cleanFeedActive ? "#f87171" : "#ef4444",
            color: props.cleanFeedActive ? "#fff" : "#fca5a5",
          }}
          onClick={props.onToggleCleanFeed}
        >
          {props.cleanFeedActive ? "CLEAN ВКЛ" : "CLEAN [D]"}
        </button>

        <button
          className="op-wing-btn"
          style={{
            background: splitMode ? "#15803d" : undefined,
            borderColor: splitMode ? "#4ade80" : undefined,
            color: splitMode ? "#fff" : undefined,
          }}
          onClick={() => setSplitMode((v) => !v)}
          title="Разделить PGM 50/50 между PGM и PVW"
        >
          {splitMode ? "50/50 ВКЛ" : "50/50"}
        </button>
        <button
          className="op-wing-btn"
          style={{
            background: logoRotation ? "#15803d" : undefined,
            borderColor: logoRotation ? "#4ade80" : undefined,
            color: logoRotation ? "#fff" : undefined,
          }}
          onClick={() => setLogoRotation((v) => !v)}
          title="Авто-ротация логотипа спонсоров каждые 6 с"
        >
          {logoRotation ? "РОТ. ЛОГО" : "ЛОГО ×3"}
        </button>
        <div className="op-wing-divider" />
        <div className="op-wing-title">СЦЕНЫ</div>
        {(
          [
            { id: "game", label: "1 · Игра", split: false, clean: false, layers: { scoreboard: true, logo: true, pip: false, lower_third: false } },
            { id: "split", label: "2 · 50/50", split: true, clean: false, layers: { scoreboard: true, logo: true, pip: false } },
            { id: "pip", label: "3 · PiP", split: false, clean: false, layers: { scoreboard: true, pip: true, lower_third: true } },
            { id: "clean", label: "4 · Чисто", split: false, clean: true, layers: {} },
          ] as const
        ).map((scene) => (
          <button
            key={scene.id}
            className="op-wing-btn"
            onClick={() => {
              setSplitMode(scene.split);
              if (props.cleanFeedActive !== scene.clean) {
                props.onToggleCleanFeed();
              }
              (Object.entries(scene.layers) as [DskLayerState["id"], boolean][]).forEach(([lid, want]) => {
                const cur = props.dskLayers.find((l) => l.id === lid)?.visible ?? false;
                if (cur !== want) props.onToggleDskLayer(lid);
              });
              props.onShowToast("СЦЕНА", scene.label);
            }}
          >
            {scene.label}
          </button>
        ))}
        {customScenes.map((scene) => (
          <div key={scene.id} style={{ display: "flex", gap: 2 }}>
            <button
              className="op-wing-btn"
              style={{ flex: 1, fontSize: 10, borderColor: "#38bdf8" }}
              onClick={() => {
                setSplitMode(scene.split);
                if (props.cleanFeedActive !== scene.clean) props.onToggleCleanFeed();
                (Object.entries(scene.layers) as [DskLayerState["id"], boolean][]).forEach(([lid, want]) => {
                  const cur = props.dskLayers.find((l) => l.id === lid)?.visible ?? false;
                  if (cur !== want) props.onToggleDskLayer(lid);
                });
                props.onShowToast("СВОЯ СЦЕНА", scene.label);
              }}
            >
              {scene.label}
            </button>
            <button
              className="op-wing-btn"
              style={{ padding: "0 4px", fontSize: 9, borderColor: "#ef4444", color: "#fca5a5" }}
              onClick={() => {
                const next = customScenes.filter((s) => s.id !== scene.id);
                setCustomScenes(next);
                try {
                  window.localStorage.setItem("mixcam_custom_scenes", JSON.stringify(next));
                } catch {
                  // ignore
                }
              }}
              title="Удалить сцену"
            >
              ✕
            </button>
          </div>
        ))}
        <button
          className="op-wing-btn"
          style={{ fontSize: 9.5, borderStyle: "dashed", color: "#7dd3fc" }}
          onClick={() => {
            const nextNum = customScenes.length + 1;
            const layers: Partial<Record<DskLayerState["id"], boolean>> = {};
            props.dskLayers.forEach((l) => {
              layers[l.id] = l.visible;
            });
            const entry = {
              id: `c-${Date.now()}`,
              label: `★ Своя ${nextNum}`,
              split: splitMode,
              clean: props.cleanFeedActive,
              layers,
            };
            const next = [...customScenes.slice(-3), entry];
            setCustomScenes(next);
            try {
              window.localStorage.setItem("mixcam_custom_scenes", JSON.stringify(next));
            } catch {
              // ignore
            }
            props.onShowToast("СЦЕНА СОХРАНЕНА", entry.label);
          }}
          title="Сохранить текущую раскладку и слои DSK как пользовательский пресет"
        >
          💾 Сохр.
        </button>
        <div className="op-wing-divider" />
        <div className="op-wing-title">МАКРОСЫ</div>
        <button className="op-wing-btn" onClick={() => props.onRunMacro("start_half")}>
          ▶ СТАРТ
        </button>
        <button className="op-wing-btn" onClick={() => props.onRunMacro("halftime")}>
          ⏸ ПАУЗА
        </button>
        <button
          className="op-wing-btn"
          disabled={props.safeMode}
          style={{ opacity: props.safeMode ? 0.5 : 1 }}
          onClick={() => props.onRunMacro("final")}
        >
          {props.safeMode ? "🔒 ФИНАЛ" : "■ ФИНАЛ"}
        </button>
        <button
          className="op-wing-btn"
          style={{ borderColor: "#f59e0b", color: "#fde68a" }}
          onClick={() => props.onRunMacro("timeout")}
          title="Пауза таймера + общий план КАМ 1 + титр"
        >
          ⏱ ТАЙМ-АУТ
        </button>
        <button
          className="op-wing-btn"
          style={{ borderColor: "#38bdf8", color: "#bae6fd" }}
          onClick={() => props.onRunMacro("second_half")}
          title="2-й тайм: период 2, сброс фолов, сброс и старт таймера"
        >
          2-й ТАЙМ
        </button>
        <button
          className="op-wing-btn"
          style={{ borderColor: "#ef4444", color: "#fca5a5" }}
          onClick={() => props.onRunMacro("emergency")}
          title="Аварийная пауза эфира: безопасный общий план КАМ 1 + логотип"
        >
          🚨 ПАУЗА ЭФ.
        </button>
      </aside>

      {/* CENTER MAIN STAGE: Large PVW/PGM + Slim Ticker + Huge 3x2 Multi-View */}
      <main className="op-wing-center">
        <div className="op-monitors-pair">
          {/* PVW Monitor (Green Tally) */}
          <div className="op-mon pvw">
            <div className="op-mon-head pvw">
              <span>PVW · {pvwMedia ? `СЛОТ ${pvwMedia.slot}` : pvwCam.label}</span>
              <span style={{ display: "flex", alignItems: "center", gap: 6, fontFamily: "monospace", fontWeight: 600 }}>
                <button
                  className="btn-sm"
                  style={{
                    padding: "0 5px",
                    minHeight: 16,
                    fontSize: 9,
                    background: showScopes ? "#0284c7" : "#0f172a",
                    borderColor: showScopes ? "#38bdf8" : "#334155",
                    color: showScopes ? "#fff" : "#94a3b8",
                  }}
                  onClick={() => setShowScopes((v) => !v)}
                  title="Живые видео-приборы: Luma Histogram, Zebra, Focus Peaking, False Color"
                >
                  📊 Scope
                </button>
                {showScopes && (
                  <button
                    className="btn-sm"
                    style={{
                      padding: "0 5px",
                      minHeight: 16,
                      fontSize: 9,
                      background: scopeMode !== "hist" ? "#15803d" : "#0f172a",
                      borderColor: "#4ade80",
                      color: "#bbf7d0",
                    }}
                    onClick={() => setScopeMode((m) => (m === "hist" ? "peak" : m === "peak" ? "false" : "hist"))}
                    title="Переключить режим: Histogram -> Focus Peaking -> False Color"
                  >
                    {scopeMode === "hist" ? "Hist" : scopeMode === "peak" ? "Peak" : "False"}
                  </button>
                )}
                {pvwMedia ? pvwMedia.name.slice(0, 18) : `${pvwCam.fps}fps · ${pvwCam.temp}°C · ${pvwCam.bat}%`}
              </span>
            </div>
            <div className="op-mon-stage" ref={pvwStageRef}>
              {renderSlotFeed(props.pvwSlot, pvwCam, pvwMedia, true)}
              {showScopes && (
                <>
                  <canvas
                    ref={scopeOverlayRef}
                    width={64}
                    height={36}
                    style={{
                      position: "absolute",
                      inset: 0,
                      width: "100%",
                      height: "100%",
                      pointerEvents: "none",
                      zIndex: 4,
                      imageRendering: "pixelated",
                    }}
                  />
                  <div
                    style={{
                      position: "absolute",
                      right: 6,
                      bottom: 6,
                      padding: "4px 6px",
                      background: "rgba(2, 6, 23, 0.85)",
                      border: `1px solid ${overexposedPct > 10 ? "#ef4444" : "#334155"}`,
                      borderRadius: 5,
                      zIndex: 5,
                      pointerEvents: "none",
                    }}
                  >
                    <div style={{ display: "flex", alignItems: "flex-end", gap: 1, height: 28, width: 64 }}>
                      {lumaBins.map((h, i) => (
                        <div
                          key={i}
                          style={{
                            flex: 1,
                            height: `${Math.max(2, h)}%`,
                            background: i >= 14 ? "#ef4444" : i >= 11 ? "#facc15" : "#38bdf8",
                          }}
                        />
                      ))}
                    </div>
                    <div style={{ fontSize: 8.5, fontFamily: "monospace", color: overexposedPct > 10 ? "#fca5a5" : "#94a3b8", marginTop: 2 }}>
                      {scopeMode.toUpperCase()} · ZEBRA: {overexposedPct}%
                    </div>
                  </div>
                </>
              )}
              {props.toast == null && (
                <div className="op-pvw-next">
                  СЛЕДУЮЩАЯ: {pvwMedia ? pvwMedia.name : pvwCam.desc}
                </div>
              )}
            </div>
          </div>

          {/* PGM Monitor (Red Tally + Real Crossfade + DSK + Futsal Foul Alert + Telestration) */}
          <div className="op-mon pgm">
            <div className="op-mon-head pgm">
              <span>● PGM · {pgmMedia ? `СЛОТ ${pgmMedia.slot}` : pgmCam.label}</span>
              <span style={{ fontFamily: "monospace", fontWeight: 600 }}>
                {effectiveCrossfade > 0
                  ? `MIX ${effectiveCrossfade}%`
                  : props.cleanFeedActive
                  ? "CLEAN FEED"
                  : "ON AIR · 1080p60"}
              </span>
            </div>
            <div className="op-mon-stage">
              {programReplay ? (
                <div style={{ position: "relative", width: "100%", height: "100%", background: "#000" }}>
                  <video
                    ref={pgmReplayVideoRef}
                    src={programReplay.url}
                    autoPlay
                    playsInline
                    onEnded={() => setProgramReplay(null)}
                    style={{ width: "100%", height: "100%", display: "block", objectFit: "contain" }}
                  />
                  <div
                    style={{
                      position: "absolute",
                      top: 8,
                      left: 8,
                      background: "#ca8a04",
                      color: "#fff",
                      padding: "2px 8px",
                      borderRadius: 5,
                      fontSize: 10,
                      fontWeight: 900,
                      zIndex: 6,
                    }}
                  >
                    ⚡ ПОВТОР {programReplay.rate}× · {programReplay.label}
                  </div>
                  <button
                    className="btn-sm"
                    style={{ position: "absolute", bottom: 10, right: 10, zIndex: 7, fontSize: 10, background: "#b91c1c", color: "#fff" }}
                    onClick={() => setProgramReplay(null)}
                  >
                    ■ Выйти из повтора
                  </button>
                </div>
              ) : splitMode ? (
                <div style={{ display: "grid", gridTemplateColumns: "1fr 1fr", width: "100%", height: "100%", gap: 2, background: "#000" }}>
                  <div style={{ position: "relative", minWidth: 0, minHeight: 0 }}>
                    {renderSlotFeed(props.pgmSlot, pgmCam, pgmMedia, true)}
                  </div>
                  <div style={{ position: "relative", minWidth: 0, minHeight: 0 }}>
                    {renderSlotFeed(props.pvwSlot, pvwCam, pvwMedia, true)}
                  </div>
                </div>
              ) : (
                renderSlotFeed(props.pgmSlot, pgmCam, pgmMedia, true)
              )}

              {/* Live Visual Crossfade Overlay (T-BAR / AUTO MIX) */}
              {effectiveCrossfade > 0 && (
                <>
                  <div
                    style={{
                      position: "absolute",
                      inset: 0,
                      opacity: effectiveCrossfade / 100,
                      pointerEvents: "none",
                      zIndex: 2,
                    }}
                  >
                    {renderSlotFeed(props.pvwSlot, pvwCam, pvwMedia, true)}
                  </div>
                  <div className="op-mix-bar" style={{ width: `${effectiveCrossfade}%` }} />
                </>
              )}

              {isLayerOn("scoreboard") && (
                <div className="op-scorebug">
                  <span style={{ background: "#dc2626", padding: "1px 5px", borderRadius: 3, fontSize: 9 }}>LIVE</span>
                  <span>{props.homeName}</span>
                  {homeFoulAlert && (
                    <span style={{ background: homeFoulAlert.bg, padding: "1px 4px", borderRadius: 3, fontSize: 9 }}>
                      {homeFoulAlert.text}
                    </span>
                  )}
                  <span style={{ color: "#facc15", fontFamily: "monospace", fontSize: 12 }}>
                    {props.homeScore}:{props.awayScore}
                  </span>
                  {awayFoulAlert && (
                    <span style={{ background: awayFoulAlert.bg, padding: "1px 4px", borderRadius: 3, fontSize: 9 }}>
                      {awayFoulAlert.text}
                    </span>
                  )}
                  <span>{props.awayName}</span>
                  <span style={{ color: "#93c5fd", fontFamily: "monospace", fontSize: 10 }}>
                    {props.period}Т {fmtClock(props.clockSec)}
                  </span>
                </div>
              )}

              {isLayerOn("logo") && (
                <div
                  className="op-logo-badge"
                  onPointerDown={(e) => startDskDrag("logo", e)}
                  style={{
                    transform: `translate(${dskOffsets.logo.x}px, ${dskOffsets.logo.y}px)`,
                    cursor: telestrationOn ? "default" : "grab",
                    touchAction: "none",
                  }}
                  title="Перетащите логотип мышкой/пальцем"
                >
                  {customLogoDataUrl ? (
                    <img
                      src={customLogoDataUrl}
                      alt="Логотип"
                      draggable={false}
                      style={{ maxHeight: 26, maxWidth: 110, objectFit: "contain", display: "block" }}
                    />
                  ) : (
                    SPONSOR_LOGOS[logoIdx]
                  )}
                </div>
              )}

              {isLayerOn("lower_third") && (
                <div
                  className="op-lower-third"
                  onPointerDown={(e) => startDskDrag("lower_third", e)}
                  style={{
                    transform: `translate(${dskOffsets.lower_third.x}px, ${dskOffsets.lower_third.y}px)`,
                    cursor: telestrationOn ? "default" : "grab",
                    touchAction: "none",
                  }}
                  title="Перетащите титр мышкой/пальцем"
                >
                  <strong>{lowerTitle}</strong>
                  <div style={{ fontSize: 9, opacity: 0.85 }}>{lowerSubtitle}</div>
                </div>
              )}

              {!props.cleanFeedActive && socialActive && (
                <div
                  style={{
                    position: "absolute",
                    bottom: isLayerOn("lower_third") ? 56 : 12,
                    left: 10,
                    maxWidth: "65%",
                    padding: "5px 10px",
                    borderRadius: 6,
                    background: "rgba(15, 23, 42, 0.92)",
                    borderLeft: "4px solid #38bdf8",
                    color: "#f8fafc",
                    fontSize: 10.5,
                    zIndex: 5,
                  }}
                >
                  <strong style={{ color: "#7dd3fc" }}>{socialAuthor}:</strong> {socialText}
                </div>
              )}

              {isLayerOn("pip") && (
                <div
                  className="op-pip-box"
                  onPointerDown={(e) => startDskDrag("pip", e)}
                  style={{
                    transform: `translate(${dskOffsets.pip.x}px, ${dskOffsets.pip.y}px)`,
                    cursor: telestrationOn ? "default" : "grab",
                    touchAction: "none",
                  }}
                  title="Перетащите PiP-окно мышкой/пальцем"
                >
                  {renderSlotFeed(props.pvwSlot, pvwCam, pvwMedia, false)}
                </div>
              )}

              <canvas
                ref={drawCanvasRef}
                width={640}
                height={360}
                onPointerDown={(e) => handleDrawPointer(e, "down")}
                onPointerMove={(e) => handleDrawPointer(e, "move")}
                onPointerUp={(e) => handleDrawPointer(e, "up")}
                onPointerLeave={(e) => handleDrawPointer(e, "up")}
                style={{
                  position: "absolute",
                  inset: 0,
                  width: "100%",
                  height: "100%",
                  pointerEvents: telestrationOn ? "auto" : "none",
                  cursor: telestrationOn ? "crosshair" : "default",
                  zIndex: 6,
                }}
              />

              {stingerFlash &&
                (stingerVideoUrl ? (
                  <video
                    src={stingerVideoUrl}
                    autoPlay
                    muted
                    playsInline
                    style={{
                      position: "absolute",
                      inset: 0,
                      width: "100%",
                      height: "100%",
                      objectFit: "cover",
                      zIndex: 8,
                      pointerEvents: "none",
                    }}
                  />
                ) : (
                  <div className="op-stinger-flash">MIXCAM LIVE</div>
                ))}
              {props.failoverBanner && (
                <div className="failover-badge" style={{ zIndex: 7 }}>{props.failoverBanner}</div>
              )}
              {props.toast && (
                <div className="pgm-toast" style={{ zIndex: 7 }}>
                  <strong>{props.toast.title}</strong> · {props.toast.sub}
                </div>
              )}
            </div>
          </div>
        </div>

        {/* Ultra-slim Ticker Bar: Recent Replays + Quick Title / Camera Wheel toggles */}
        <div className="op-ticker">
          <div style={{ display: "flex", gap: 6, alignItems: "center", flexWrap: "wrap" }}>
            <strong style={{ color: "#94a3b8" }}>ПОВТОРЫ:</strong>
            {props.events.length === 0 ? (
              <span style={{ color: "#64748b" }}>Пока нет клипов</span>
            ) : (
              props.events.slice(0, 3).map((ev, i) => (
                <button
                  key={`${ev.clock}-${ev.tag}-${i}`}
                  className="op-replay-chip"
                  style={{ cursor: "pointer", color: "#e2e8f0" }}
                  onClick={async () => {
                    setSelectedEvent(ev);
                    setSelectedClipUrl(null);
                    if (!props.token) return;
                    try {
                      const res = await fetch(`${props.apiBase}/api/clips`, {
                        headers: { Authorization: `Bearer ${props.token}` },
                      });
                      if (!res.ok) return;
                      const data = await res.json();
                      const match = (data.clips ?? []).find((c: { name: string; url: string }) =>
                        c.name.includes(`cam${ev.cam}`)
                      ) ?? (data.clips ?? [])[0];
                      if (match?.url) {
                        setSelectedClipUrl(`${props.apiBase}${match.url}?token=${encodeURIComponent(props.token)}`);
                      }
                    } catch {
                      // Ignore network errors
                    }
                  }}
                  title="Открыть карточку клипа / повтора"
                >
                  ▶ {ev.clock} {ev.label} · К{ev.cam}
                </button>
              ))
            )}
          </div>
          <div style={{ display: "flex", gap: 6, alignItems: "center" }}>
            {rttHistory.length > 1 && (
              <div
                style={{
                  display: "flex",
                  alignItems: "center",
                  gap: 4,
                  padding: "2px 6px",
                  borderRadius: 5,
                  background: "#020617",
                  border: "1px solid #334155",
                }}
                title={`Живой график RTT КАМ ${pvwCam.id} (мс)`}
              >
                <svg width={54} height={14} viewBox="0 0 54 14" style={{ display: "block" }}>
                  <polyline
                    fill="none"
                    stroke={pvwCam.rtt >= 80 ? "#ef4444" : pvwCam.rtt >= 30 ? "#facc15" : "#4ade80"}
                    strokeWidth={1.6}
                    points={rttHistory
                      .map((v, i) => {
                        const x = (i / Math.max(1, rttHistory.length - 1)) * 54;
                        const y = 13 - Math.min(12, (v / 120) * 12);
                        return `${x.toFixed(1)},${y.toFixed(1)}`;
                      })
                      .join(" ")}
                  />
                </svg>
                <span style={{ fontSize: 9.5, fontFamily: "monospace", color: pvwCam.rtt >= 80 ? "#fca5a5" : "#94a3b8" }}>
                  {pvwCam.rtt}ms · ABR {pvwCam.rtt >= 120 ? "2.5M" : pvwCam.rtt >= 60 ? "4M" : pvwCam.fps >= 55 ? "10M" : "6M"}
                </span>
              </div>
            )}
            <button
              className="btn-sm"
              style={{
                padding: "2px 8px",
                minHeight: 24,
                fontSize: 10,
                background: pttActive ? "#b91c1c" : "#1e293b",
                borderColor: pttActive ? "#f87171" : "#38bdf8",
                color: pttActive ? "#fff" : "#bae6fd",
                userSelect: "none",
              }}
              onPointerDown={async () => {
                setPttActive(true);
                props.onSendCue(pvwCam.id, "📢 ГОВОРИТ РЕЖИССЁР (PTT)");
                try {
                  if (navigator.mediaDevices?.getUserMedia) {
                    const stream = await navigator.mediaDevices.getUserMedia({ audio: true });
                    pttStreamRef.current = stream;
                    pttChunksRef.current = [];
                    if (typeof MediaRecorder !== "undefined") {
                      const rec = new MediaRecorder(stream);
                      rec.ondataavailable = (ev) => {
                        if (ev.data.size > 0) pttChunksRef.current.push(ev.data);
                      };
                      rec.onstop = () => {
                        const blob = new Blob(pttChunksRef.current, { type: rec.mimeType || "audio/webm" });
                        if (blob.size > 0 && props.token) {
                          const reader = new FileReader();
                          reader.onload = () => {
                            if (typeof reader.result === "string") {
                              const b64 = reader.result.split(",")[1] || "";
                              fetch(`${props.apiBase}/api/intercom/send`, {
                                method: "POST",
                                headers: {
                                  "Content-Type": "application/json",
                                  Authorization: `Bearer ${props.token}`,
                                },
                                body: JSON.stringify({ slot: pvwCam.id, mime: blob.type || "audio/webm", audio_b64: b64 }),
                              }).catch(() => {});
                            }
                          };
                          reader.readAsDataURL(blob);
                        }
                      };
                      rec.start();
                      pttRecorderRef.current = rec;
                    }
                  }
                } catch {
                  // Mic permission denied — visual cue still sent
                }
              }}
              onPointerUp={() => {
                setPttActive(false);
                if (pttRecorderRef.current && pttRecorderRef.current.state !== "inactive") {
                  pttRecorderRef.current.stop();
                }
                pttRecorderRef.current = null;
                pttStreamRef.current?.getTracks().forEach((t) => t.stop());
                pttStreamRef.current = null;
              }}
              onPointerLeave={() => {
                if (!pttActive) return;
                setPttActive(false);
                if (pttRecorderRef.current && pttRecorderRef.current.state !== "inactive") {
                  pttRecorderRef.current.stop();
                }
                pttRecorderRef.current = null;
                pttStreamRef.current?.getTracks().forEach((t) => t.stop());
                pttStreamRef.current = null;
              }}
              title="Удерживайте для голосовой связи (PTT → /api/intercom/send + OLED cue)"
            >
              {pttActive ? "📢 В ЭФИР (PTT)" : "📢 PTT"}
            </button>
            <button
              className="btn-sm"
              style={{
                padding: "2px 8px",
                minHeight: 24,
                fontSize: 10,
                background: socialActive ? "#0284c7" : "#1e293b",
                borderColor: socialActive ? "#38bdf8" : "#334155",
              }}
              onClick={() => setShowSocialEditor((v) => !v)}
              title="Вывести комментарий зрителя в эфир (Social Overlay)"
            >
              💬 Чат
            </button>
            <button
              className="btn-sm"
              style={{ padding: "2px 8px", minHeight: 24, fontSize: 10, borderColor: "#22c55e", color: "#86efac" }}
              onClick={async () => {
                let serverOk = false;
                try {
                  const r = await fetch(`${props.apiBase}/health`);
                  serverOk = r.ok;
                } catch {
                  serverOk = false;
                }
                const liveCams = props.cams.filter((c) => c.real && !c.offline).length;
                const hotCams = props.cams.filter((c) => !c.offline && c.temp >= 45).map((c) => `К${c.id}`);
                const lowFps = props.cams.filter((c) => !c.offline && c.fps < 50).map((c) => `К${c.id}`);
                const issues: string[] = [];
                if (!serverOk) issues.push("Control Plane /health недоступен");
                if (liveCams === 0) issues.push("нет живых камер (демо-режим)");
                if (hotCams.length > 0) issues.push(`нагрев ${hotCams.join(",")}`);
                if (lowFps.length > 0) issues.push(`FPS<50: ${lowFps.join(",")}`);
                if (!props.recording) issues.push("REC выкл");
                props.onShowToast(
                  issues.length === 0 ? "PRE-FLIGHT: ГОТОВ К ЭФИРУ" : "PRE-FLIGHT: ПРОВЕРЬТЕ",
                  issues.length === 0
                    ? `Сервер OK · Живых камер: ${liveCams} · REC ВКЛ`
                    : issues.join(" · ")
                );
              }}
              title="Автоматическая проверка готовности к эфиру (сервер, камеры, температура, FPS, запись)"
            >
              ✓ Чек
            </button>
            <button
              className="btn-sm"
              style={{ padding: "2px 8px", minHeight: 24, fontSize: 10 }}
              onClick={() => {
                const guestUrl = `${window.location.origin}/studio?tab=modules`;
                if (navigator.clipboard) navigator.clipboard.writeText(guestUrl).catch(() => {});
                props.onShowToast("🎙 ГОСТЬ / КОММЕНТАТОР", "Ссылка скопирована в буфер обмена");
              }}
              title="Скопировать ссылку приглашения удалённого комментатора"
            >
              🎙 Гость
            </button>
            <button
              className="btn-sm"
              style={{ padding: "2px 8px", minHeight: 24, fontSize: 10 }}
              onClick={props.onExportSummary}
              title="Скачать JSON-итоги матча (счёт, фолы, события, Consent Gate)"
            >
              📦 Итоги
            </button>
            <button
              className="btn-sm"
              style={{
                padding: "2px 8px",
                minHeight: 24,
                fontSize: 10,
                background: showTitleEditor ? "#15803d" : "#1e293b",
                borderColor: showTitleEditor ? "#4ade80" : "#334155",
              }}
              onClick={() => setShowTitleEditor((v) => !v)}
            >
              ✎ ТИТР
            </button>
            <button
              className="btn-sm"
              style={{
                padding: "2px 8px",
                minHeight: 24,
                fontSize: 10,
                background: showWheelDrawer ? "#0284c7" : "#1e293b",
                borderColor: showWheelDrawer ? "#38bdf8" : "#334155",
              }}
              onClick={() => setShowWheelDrawer((v) => !v)}
            >
              ⚙ КАМ {pvwCam.id}
            </button>
          </div>
        </div>

        {selectedEvent && (
          <div className="op-wheel-inline" style={{ borderColor: "#facc15", justifyContent: "space-between", flexWrap: "wrap" }}>
            <span style={{ fontSize: 11, color: "#fef08a" }}>
              <strong>ПОВТОР:</strong> {selectedEvent.clock} · {selectedEvent.label} · КАМ {selectedEvent.cam} (период {selectedEvent.period}Т)
            </span>
            {selectedClipUrl && (
              <video
                src={selectedClipUrl}
                controls
                autoPlay
                muted
                playsInline
                style={{ width: 220, height: 124, borderRadius: 6, background: "#000", border: "1px solid #334155" }}
              />
            )}
            <div style={{ display: "flex", gap: 6, alignItems: "center" }}>
              {selectedClipUrl && (
                <>
                  <button
                    className="btn-sm"
                    style={{ fontSize: 10 }}
                    onClick={() => setReplayRate((r) => (r === 0.5 ? 1 : 0.5))}
                    title="Переключить скорость повтора (0.5× slow-mo / 1×)"
                  >
                    {replayRate}×
                  </button>
                  <button
                    className="btn-sm"
                    style={{ fontSize: 10, background: "#ca8a04", borderColor: "#facc15", color: "#fff" }}
                    onClick={() => {
                      setProgramReplay({ url: selectedClipUrl, rate: replayRate, label: selectedEvent.label });
                      setSelectedEvent(null);
                    }}
                  >
                    ▶ В ЭФИР
                  </button>
                  <a
                    href={selectedClipUrl}
                    download
                    className="btn-sm"
                    style={{ fontSize: 10, textDecoration: "none", display: "inline-flex", alignItems: "center" }}
                  >
                    ⬇ MP4
                  </a>
                </>
              )}
              <button
                className="btn-sm"
                style={{ fontSize: 10, background: "#15803d", borderColor: "#4ade80", color: "#fff" }}
                onClick={() => {
                  props.onSelectPvw(selectedEvent.cam);
                  props.onShowToast("ПОВТОР → PVW", `${selectedEvent.label} · КАМ ${selectedEvent.cam}`);
                  setSelectedEvent(null);
                  setSelectedClipUrl(null);
                }}
              >
                В PVW
              </button>
              <button
                className="btn-sm"
                style={{ fontSize: 10 }}
                onClick={() => {
                  setSelectedEvent(null);
                  setSelectedClipUrl(null);
                }}
              >
                Закрыть
              </button>
            </div>
          </div>
        )}

        {showSocialEditor && (
          <div className="op-wheel-inline" style={{ borderColor: "#38bdf8", flexWrap: "wrap" }}>
            <strong style={{ fontSize: 11, color: "#7dd3fc" }}>💬 Чат:</strong>
            <input
              value={socialAuthor}
              onChange={(e) => setSocialAuthor(e.target.value)}
              style={{ width: 110, fontSize: 11, padding: "3px 6px", background: "#020617", color: "#fff", border: "1px solid #334155", borderRadius: 5 }}
            />
            <input
              value={socialText}
              onChange={(e) => setSocialText(e.target.value)}
              style={{ flex: 1, minWidth: 160, fontSize: 11, padding: "3px 6px", background: "#020617", color: "#fff", border: "1px solid #334155", borderRadius: 5 }}
            />
            <button
              className="btn-sm"
              style={{ fontSize: 10 }}
              onClick={() => {
                if (!socialText.trim()) return;
                setSocialQueue((q) => [...q.slice(-7), { author: socialAuthor.trim() || "@viewer", text: socialText.trim() }]);
              }}
              title="Добавить комментарий в очередь"
            >
              + В очередь
            </button>
            <button
              className="btn-sm"
              style={{ fontSize: 10, borderColor: "#38bdf8", color: "#bae6fd" }}
              onClick={async () => {
                if (!props.token) return;
                try {
                  const res = await fetch(`${props.apiBase}/api/chat/messages`, {
                    headers: { Authorization: `Bearer ${props.token}` },
                  });
                  if (!res.ok) return;
                  const data = await res.json();
                  const incoming = (data.messages ?? []) as Array<{ author: string; text: string }>;
                  if (incoming.length > 0) {
                    setSocialQueue(incoming.slice(-8).map((m) => ({ author: m.author, text: m.text })));
                    props.onShowToast("ЧАТ ОБНОВЛЁН", `Загружено сообщений: ${incoming.length}`);
                  } else {
                    props.onShowToast("ЧАТ ПУСТ", "Шлите POST /api/chat/ingest");
                  }
                } catch {
                  props.onShowToast("ОШИБКА ЧАТА", "Control Plane недоступен");
                }
              }}
              title="Загрузить живые комментарии из /api/chat/messages (YouTube/VK/TG webhook)"
            >
              ↻ API
            </button>
            <button
              className="btn-sm"
              style={{
                fontSize: 10,
                background: socialActive ? "#b91c1c" : "#15803d",
                borderColor: socialActive ? "#f87171" : "#4ade80",
                color: "#fff",
              }}
              onClick={() => setSocialActive((v) => !v)}
            >
              {socialActive ? "Скрыть" : "В эфир"}
            </button>
            <div style={{ display: "flex", gap: 4, width: "100%", flexWrap: "wrap", marginTop: 4 }}>
              {socialQueue.map((item, idx) => (
                <button
                  key={`${item.author}-${idx}`}
                  className="btn-sm"
                  style={{ fontSize: 9.5, padding: "2px 6px", borderColor: "#0284c7" }}
                  onClick={() => {
                    setSocialAuthor(item.author);
                    setSocialText(item.text);
                    setSocialActive(true);
                  }}
                >
                  {item.author}: {item.text.slice(0, 24)}
                </button>
              ))}
            </div>
          </div>
        )}

        {showTitleEditor && (
          <div className="op-wheel-inline" style={{ borderColor: "#4ade80", flexWrap: "wrap" }}>
            <strong style={{ fontSize: 11, color: "#86efac", whiteSpace: "nowrap" }}>Титр:</strong>
            <input
              value={lowerTitle}
              onChange={(e) => setLowerTitle(e.target.value)}
              placeholder="Заголовок нижней трети"
              style={{ flex: 1, minWidth: 140, fontSize: 11, padding: "3px 6px", background: "#020617", color: "#fff", border: "1px solid #334155", borderRadius: 5 }}
            />
            <input
              value={lowerSubtitle}
              onChange={(e) => setLowerSubtitle(e.target.value)}
              placeholder="Подзаголовок"
              style={{ flex: 1, minWidth: 140, fontSize: 11, padding: "3px 6px", background: "#020617", color: "#fff", border: "1px solid #334155", borderRadius: 5 }}
            />
            <div style={{ display: "flex", gap: 4, alignItems: "center" }}>
              {TEAM_PRESETS.map(([h, a]) => (
                <button
                  key={`${h}-${a}`}
                  className="btn-sm"
                  style={{ fontSize: 9.5, padding: "2px 6px" }}
                  onClick={() => {
                    props.onTeamNamesChange(h, a);
                    setLowerTitle(`${h} — ${a}`);
                  }}
                >
                  {h}/{a}
                </button>
              ))}
              <label
                className="btn-sm"
                style={{ fontSize: 9.5, padding: "2px 6px", cursor: "pointer", background: "#0f172a", borderColor: "#38bdf8", color: "#bae6fd" }}
                title="Загрузить свой PNG/SVG/WebP логотип канала или спонсора"
              >
                🖼 PNG-лого
                <input
                  type="file"
                  accept="image/png,image/svg+xml,image/webp,image/jpeg"
                  style={{ display: "none" }}
                  onChange={(e) => {
                    const file = e.target.files?.[0];
                    if (!file) return;
                    const reader = new FileReader();
                    reader.onload = () => {
                      if (typeof reader.result === "string") {
                        setCustomLogoDataUrl(reader.result);
                        try {
                          window.localStorage.setItem("mixcam_custom_logo", reader.result);
                        } catch {
                          // ignore quota errors
                        }
                        props.onShowToast("ЛОГОТИП ЗАГРУЖЕН", file.name);
                      }
                    };
                    reader.readAsDataURL(file);
                  }}
                />
              </label>
              {customLogoDataUrl && (
                <button
                  className="btn-sm"
                  style={{ fontSize: 9.5, padding: "2px 6px", borderColor: "#ef4444", color: "#fca5a5" }}
                  onClick={() => {
                    setCustomLogoDataUrl(null);
                    try {
                      window.localStorage.removeItem("mixcam_custom_logo");
                    } catch {
                      // ignore
                    }
                  }}
                  title="Сбросить свой логотип на стандартный"
                >
                  ✕ Лого
                </button>
              )}
              <button
                className="btn-sm"
                style={{ fontSize: 9.5, padding: "2px 6px" }}
                onClick={() => {
                  const zero = { logo: { x: 0, y: 0 }, lower_third: { x: 0, y: 0 }, pip: { x: 0, y: 0 } };
                  setDskOffsets(zero);
                  try {
                    window.localStorage.removeItem("mixcam_dsk_offsets");
                  } catch {
                    // ignore
                  }
                }}
                title="Сбросить позиции логотипа, титра и PiP"
              >
                ↺ Поз.
              </button>
              <label
                className="btn-sm"
                style={{ fontSize: 9.5, padding: "2px 6px", cursor: "pointer", borderColor: "#f59e0b", color: "#fde68a" }}
                title="Загрузить свой Stinger-переход (WebM/MP4 с прозрачностью)"
              >
                🎬 Stinger
                <input
                  type="file"
                  accept="video/webm,video/mp4"
                  style={{ display: "none" }}
                  onChange={(e) => {
                    const file = e.target.files?.[0];
                    if (!file) return;
                    if (stingerVideoUrl) URL.revokeObjectURL(stingerVideoUrl);
                    setStingerVideoUrl(URL.createObjectURL(file));
                    props.onShowToast("STINGER ЗАГРУЖЕН", file.name);
                  }}
                />
              </label>
            </div>
            <div style={{ display: "flex", gap: 4, width: "100%", alignItems: "center", marginTop: 4, flexWrap: "wrap" }}>
              <strong style={{ fontSize: 10, color: "#fde68a" }}>GT Игрок:</strong>
              <input
                value={playerNum}
                onChange={(e) => setPlayerNum(e.target.value)}
                style={{ width: 36, fontSize: 10.5, padding: "2px 4px", background: "#020617", color: "#fff", border: "1px solid #334155", borderRadius: 4 }}
              />
              <input
                value={playerName}
                onChange={(e) => setPlayerName(e.target.value)}
                style={{ width: 120, fontSize: 10.5, padding: "2px 5px", background: "#020617", color: "#fff", border: "1px solid #334155", borderRadius: 4 }}
              />
              <input
                value={playerRole}
                onChange={(e) => setPlayerRole(e.target.value)}
                style={{ width: 100, fontSize: 10.5, padding: "2px 5px", background: "#020617", color: "#fff", border: "1px solid #334155", borderRadius: 4 }}
              />
              <button
                className="btn-sm"
                style={{ fontSize: 9.5, padding: "2px 8px", background: "#ca8a04", borderColor: "#facc15", color: "#fff" }}
                onClick={() => {
                  setLowerTitle(`#${playerNum} ${playerName}`);
                  setLowerSubtitle(playerRole);
                  if (!isLayerOn("lower_third")) props.onToggleDskLayer("lower_third");
                  props.onShowToast("GT КАРТОЧКА", `#${playerNum} ${playerName}`);
                }}
              >
                ▶ Показать
              </button>
            </div>
          </div>
        )}

        {showWheelDrawer && (
          <div className="op-wheel-inline">
            <strong style={{ fontSize: 11, color: "#7dd3fc", whiteSpace: "nowrap" }}>
              Колесо · {pvwCam.label}
            </strong>
            <div style={{ display: "flex", gap: 4 }}>
              {(Object.keys(PARAM_META) as ControlWheelParam[]).map((param) => (
                <button
                  key={param}
                  className="btn-sm"
                  style={{
                    fontSize: 10,
                    background: activeParam === param ? "#0284c7" : undefined,
                    borderColor: activeParam === param ? "#38bdf8" : undefined,
                    color: activeParam === param ? "#fff" : undefined,
                  }}
                  onClick={() => setActiveParam(param)}
                >
                  {PARAM_META[param].label}
                </button>
              ))}
            </div>
            <input
              type="range"
              min={wheelMeta.min}
              max={wheelMeta.max}
              step={wheelMeta.step}
              value={wheelValues[activeParam]}
              onChange={(e) => props.onCameraParamChange(pvwCam.id, activeParam, Number(e.target.value))}
              style={{ flex: 1 }}
            />
            <span style={{ fontFamily: "monospace", fontSize: 11, fontWeight: 700, minWidth: 48, textAlign: "right" }}>
              {activeParam === "zoom" || activeParam === "ev"
                ? `${wheelValues[activeParam].toFixed(1)}${wheelMeta.unit}`
                : `${Math.round(wheelValues[activeParam])}${wheelMeta.unit}`}
            </span>
            <button className="btn-sm" style={{ fontSize: 10 }} onClick={() => props.onResetCameraControls(pvwCam.id)}>
              Сброс
            </button>
            <div style={{ display: "flex", gap: 4, borderLeft: "1px solid #334155", paddingLeft: 8 }}>
              <button
                className="btn-sm"
                style={{
                  fontSize: 9.5,
                  padding: "2px 6px",
                  background: pflSlot === pvwCam.id ? "#1d4ed8" : undefined,
                  borderColor: pflSlot === pvwCam.id ? "#60a5fa" : undefined,
                  color: pflSlot === pvwCam.id ? "#fff" : undefined,
                }}
                onClick={() => setPflSlot((cur) => (cur === pvwCam.id ? null : pvwCam.id))}
                title="Прослушать звук этой камеры в наушниках (PFL)"
              >
                {pflSlot === pvwCam.id ? "🎧 PFL ВКЛ" : "🎧 PFL"}
              </button>
              {["Шире", "Крупнее", "На мяч", "Горизонт"].map((cue) => (
                <button
                  key={cue}
                  className="btn-sm"
                  style={{
                    fontSize: 9.5,
                    padding: "2px 6px",
                    background: lastCue === `${pvwCam.id}:${cue}` ? "#ca8a04" : undefined,
                  }}
                  onClick={() => {
                    setLastCue(`${pvwCam.id}:${cue}`);
                    props.onSendCue(pvwCam.id, cue);
                  }}
                  title="Подсказка оператору на OLED-экран (WS v0.2 camera.cue)"
                >
                  {cue}
                </button>
              ))}
            </div>
          </div>
        )}

        {/* Huge 3x2 Multi-View Source Matrix (Cameras 1-4 + LIVE Media Slots 5-6!) */}
        <div className="op-multiview-wings">
          {props.cams.map((cam) => {
            const isPgm = cam.id === props.pgmSlot;
            const isPvw = cam.id === props.pvwSlot;
            const border = isPgm ? "3px solid #ef4444" : isPvw ? "3px solid #22c55e" : "2px solid #263244";
            return (
              <button
                key={cam.id}
                onClick={() => props.onSelectPvw(cam.id)}
                onDoubleClick={() => {
                  props.onSelectPvw(cam.id);
                  if (cam.id !== props.pgmSlot) props.onTransition("CUT");
                }}
                disabled={cam.offline}
                className="op-tile-btn"
                style={{ border, opacity: cam.offline ? 0.45 : 1 }}
                title="1 клик → PVW · 2 клика → CUT в эфир"
              >
                <div className="op-tile-stage">
                  <CourtCanvas
                    cam={cam}
                    width={320}
                    height={180}
                    ducking={props.ducking}
                    stream={props.whepStreams[cam.id] ?? null}
                  />
                  <span
                    className="op-tile-badge"
                    style={{ background: isPgm ? "#dc2626" : isPvw ? "#16a34a" : "rgba(15,23,42,0.86)" }}
                  >
                    {isPgm ? "● PGM" : isPvw ? "PVW" : cam.label}
                  </span>
                  <div className="vu-meter" aria-hidden="true">
                    <div className="vu-meter-fill" style={{ height: `${getVuPct(cam)}%` }} />
                  </div>
                </div>
                <div
                  className="op-tile-foot"
                  style={{ background: isPgm ? "#450a0a" : isPvw ? "#052e16" : "#0f172a" }}
                >
                  <strong style={{ fontSize: 10, display: "flex", alignItems: "center", gap: 5 }}>
                    <span className={`health-dot ${getHealthClass(cam)}`} />
                    {cam.label}
                  </strong>
                  <span style={{ fontFamily: "monospace", color: "#94a3b8", fontSize: 9 }}>
                    {cam.fps}fps · {cam.bat}%
                  </span>
                </div>
              </button>
            );
          })}

          {([5, 6] as const).map((slotNum) => {
            const asset = mediaAssets[slotNum];
            const isPgm = props.pgmSlot === slotNum;
            const isPvw = props.pvwSlot === slotNum;
            const label = slotNum === 5 ? "СЛОТ 5 · МЕДИА" : "СЛОТ 6 · ПАУЗА";
            const inputRef = slotNum === 5 ? fileInput5Ref : fileInput6Ref;

            if (!asset) {
              return (
                <div key={slotNum} className="op-tile-media" style={{ gap: 4 }}>
                  <strong style={{ color: "#cbd5e1", fontSize: 10.5 }}>{label}</strong>
                  <div style={{ display: "flex", gap: 4 }}>
                    <button
                      type="button"
                      className="btn-sm"
                      style={{ fontSize: 9.5, padding: "3px 6px" }}
                      onClick={() => inputRef.current?.click()}
                    >
                      📁 MP4/PNG
                    </button>
                    <button
                      type="button"
                      className="btn-sm"
                      style={{ fontSize: 9.5, padding: "3px 6px" }}
                      onClick={() => handleConnectUvc(slotNum)}
                    >
                      🔌 UVC/HDMI
                    </button>
                  </div>
                  <span style={{ fontSize: 8.5, color: "#475569" }}>ISourceAdapter</span>
                </div>
              );
            }

            return (
              <div
                key={slotNum}
                className="op-tile-media-loaded"
                style={{
                  border: isPgm ? "3px solid #ef4444" : isPvw ? "3px solid #22c55e" : "2px solid #334155",
                }}
                onClick={() => props.onSelectPvw(slotNum)}
                onDoubleClick={() => {
                  props.onSelectPvw(slotNum);
                  if (props.pgmSlot !== slotNum) props.onTransition("CUT");
                }}
                role="button"
                tabIndex={0}
              >
                <div className="op-tile-stage">
                  {renderSlotFeed(slotNum, pvwCam, asset, false)}
                  <span
                    className="op-tile-badge"
                    style={{ background: isPgm ? "#dc2626" : isPvw ? "#16a34a" : "rgba(15,23,42,0.86)" }}
                  >
                    {isPgm ? "● PGM" : isPvw ? "PVW" : `СЛОТ ${slotNum}`}
                  </span>
                  <button
                    type="button"
                    className="op-tile-clear"
                    onClick={(e) => {
                      e.stopPropagation();
                      handleClearMedia(slotNum);
                    }}
                    title="Убрать медиафайл"
                  >
                    ×
                  </button>
                </div>
                <div className="op-tile-foot" style={{ background: isPgm ? "#450a0a" : isPvw ? "#052e16" : "#0f172a" }}>
                  <strong style={{ fontSize: 10, overflow: "hidden", textOverflow: "ellipsis", whiteSpace: "nowrap" }}>
                    {asset.name}
                  </strong>
                  <span style={{ fontSize: 9, color: "#94a3b8" }}>{asset.kind === "video" ? "MP4" : "IMG"}</span>
                </div>
              </div>
            );
          })}
        </div>
      </main>

      {/* RIGHT THUMB WING: Live Switching + Undo CUT + Vertical T-Bar + Score + Replay + REC */}
      <aside className="op-wing op-wing-right" aria-label="Правая панель эфира и счёта">
        <div className="op-wing-title">ЭФИР</div>
        <button className="op-wing-btn op-wing-cut" onClick={() => props.onTransition("CUT")}>
          CUT
        </button>
        <div className="op-wing-pair">
          <button className="op-wing-btn" onClick={runAnimatedMix}>
            MIX
          </button>
          <button
            className="op-wing-btn"
            disabled={!props.canUndoCut}
            style={{ opacity: props.canUndoCut ? 1 : 0.45 }}
            onClick={props.onUndoCut}
            title="Вернуть предыдущую камеру в PGM (Undo CUT)"
          >
            ↩
          </button>
        </div>
        <button className="op-wing-btn" onClick={triggerStinger}>
          STINGER
        </button>

        <div className="op-wing-tbar">
          <span style={{ fontSize: 9, fontWeight: 800, color: "#94a3b8" }}>T-BAR {tBar}%</span>
          <input
            type="range"
            min={0}
            max={100}
            value={tBar}
            onChange={(e) => handleTBarChange(Number(e.target.value))}
            className="op-wing-tbar-slider"
            aria-label="T-Bar transition fader"
          />
          <span style={{ fontSize: 8, color: "#64748b" }}>ПЛАВНО</span>
        </div>

        <button
          className="op-wing-btn op-wing-goal"
          onClick={() => props.onGoalReplay(12, "16:9", true)}
        >
          ⚡ ГОЛ+
          <br />
          ПОВТОР
        </button>

        <div className="op-wing-pair">
          <button className="op-wing-btn" onClick={() => props.onAdjScore("home", 1)}>
            +1 Д
          </button>
          <button className="op-wing-btn" onClick={() => props.onAdjScore("away", 1)}>
            +1 Г
          </button>
        </div>

        <div className="op-wing-pair">
          <button
            className="op-wing-btn"
            style={{ background: props.homeFouls >= 5 ? "#7f1d1d" : props.homeFouls === 4 ? "#713f12" : undefined }}
            onClick={() => {
              props.onAdjFoul("home", 1);
              props.onAddMarker("FOUL");
            }}
            title="Добавить фол хозяевам (Ф4 жёлтый, Ф5 10м красный)"
          >
            +Ф Д ({props.homeFouls})
          </button>
          <button
            className="op-wing-btn"
            style={{ background: props.awayFouls >= 5 ? "#7f1d1d" : props.awayFouls === 4 ? "#713f12" : undefined }}
            onClick={() => {
              props.onAdjFoul("away", 1);
              props.onAddMarker("FOUL");
            }}
            title="Добавить фол гостям (Ф4 жёлтый, Ф5 10м красный)"
          >
            +Ф Г ({props.awayFouls})
          </button>
        </div>

        <button
          className="op-wing-btn"
          style={{
            fontFamily: "monospace",
            background: props.clockRunning ? "#1d4ed8" : undefined,
            borderColor: props.clockRunning ? "#60a5fa" : undefined,
            color: props.clockRunning ? "#fff" : undefined,
          }}
          onClick={props.onToggleClock}
        >
          {props.clockRunning ? "⏸" : "▶"} {fmtClock(props.clockSec)}
        </button>

        <button
          className="op-wing-btn op-wing-rec"
          disabled={props.safeMode && props.recording}
          title={props.safeMode && props.recording ? "Отключите Safe Mode для остановки записи" : undefined}
          style={{
            background: props.recording ? "#b91c1c" : "#450a0a",
            borderColor: props.recording ? "#f87171" : "#ef4444",
            color: props.recording ? "#fff" : "#fca5a5",
            opacity: props.safeMode && props.recording ? 0.55 : 1,
          }}
          onClick={props.onToggleRecording}
        >
          {props.recording ? (props.safeMode ? "🔒 REC" : "■ СТОП") : "● REC fMP4"}
        </button>
      </aside>
    </div>
  );
}
