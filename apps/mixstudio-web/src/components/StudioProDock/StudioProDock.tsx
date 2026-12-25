import { useMemo, useState } from "react";

export type ControlWheelParam = "zoom" | "focus" | "iso" | "ev" | "wb";

export interface DskLayerState {
  id: "scoreboard" | "logo" | "lower_third" | "pip" | "telestration";
  label: string;
  zIndex: number;
  visible: boolean;
}

export interface CameraControlValues {
  zoom: number;   // 1.0 - 5.0x
  focus: number;  // 0 - 100%
  iso: number;    // 50 - 3200
  ev: number;     // -2.0 - +2.0
  wb: number;     // 2800 - 7500 K
}

export const INITIAL_DSK_LAYERS: DskLayerState[] = [
  { id: "scoreboard", label: "Табло (Scoreboard)", zIndex: 50, visible: true },
  { id: "logo", label: "Логотип канала", zIndex: 40, visible: true },
  { id: "lower_third", label: "Нижняя треть (Титры)", zIndex: 30, visible: false },
  { id: "pip", label: "PiP-врезка (Гость / Интервью)", zIndex: 20, visible: false },
  { id: "telestration", label: "Telestration (Разбор кадра)", zIndex: 60, visible: false },
];

export const DEFAULT_CAMERA_CONTROLS: CameraControlValues = {
  zoom: 1.0,
  focus: 50,
  iso: 400,
  ev: 0.0,
  wb: 5200,
};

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

interface StudioProDockProps {
  pvwSlot: number;
  pgmSlot: number;
  cameraControls: Record<number, CameraControlValues>;
  dskLayers: DskLayerState[];
  cleanFeedActive: boolean;
  lastHotkey: string | null;
  onCameraParamChange: (slot: number, param: ControlWheelParam, value: number) => void;
  onResetCameraControls: (slot: number) => void;
  onToggleDskLayer: (id: DskLayerState["id"]) => void;
  onToggleCleanFeed: () => void;
}

export function StudioProDock({
  pvwSlot,
  pgmSlot,
  cameraControls,
  dskLayers,
  cleanFeedActive,
  lastHotkey,
  onCameraParamChange,
  onResetCameraControls,
  onToggleDskLayer,
  onToggleCleanFeed,
}: StudioProDockProps) {
  const [targetBus, setTargetBus] = useState<"PVW" | "PGM">("PVW");
  const [activeParam, setActiveParam] = useState<ControlWheelParam>("zoom");

  const activeSlot = targetBus === "PVW" ? pvwSlot : pgmSlot;
  const values = cameraControls[activeSlot] ?? DEFAULT_CAMERA_CONTROLS;
  const meta = PARAM_META[activeParam];
  const currentValue = values[activeParam];

  const activeDskCount = useMemo(
    () => (cleanFeedActive ? 0 : dskLayers.filter((l) => l.visible).length),
    [cleanFeedActive, dskLayers]
  );

  const dialPercent = ((currentValue - meta.min) / (meta.max - meta.min)) * 100;

  return (
    <div
      className="card"
      style={{
        display: "grid",
        gridTemplateColumns: "1.15fr 1fr 0.9fr",
        gap: 12,
        padding: 12,
        marginTop: 10,
      }}
    >
      {/* 1. Context Control Wheel (camera.control seam for WS v0.2) */}
      <div style={{ borderRight: "1px solid #1f2937", paddingRight: 12 }}>
        <div style={{ display: "flex", justifyContent: "space-between", alignItems: "center", marginBottom: 8 }}>
          <strong style={{ fontSize: 12, color: "#93c5fd" }}>
            Колесо камеры · КАМ {activeSlot}
          </strong>
          <div style={{ display: "flex", gap: 4 }}>
            <button
              className={`btn-sm ${targetBus === "PVW" ? "on" : ""}`}
              onClick={() => setTargetBus("PVW")}
              style={{ fontSize: 10 }}
            >
              PVW ({pvwSlot})
            </button>
            <button
              className={`btn-sm ${targetBus === "PGM" ? "on" : ""}`}
              onClick={() => setTargetBus("PGM")}
              style={{ fontSize: 10 }}
            >
              PGM ({pgmSlot})
            </button>
          </div>
        </div>

        <div style={{ display: "flex", gap: 4, flexWrap: "wrap", marginBottom: 10 }}>
          {(Object.keys(PARAM_META) as ControlWheelParam[]).map((param) => (
            <button
              key={param}
              className={`btn-sm ${activeParam === param ? "on" : ""}`}
              onClick={() => setActiveParam(param)}
              style={{ fontSize: 10, padding: "3px 8px" }}
            >
              {PARAM_META[param].label}
            </button>
          ))}
        </div>

        <div style={{ display: "flex", alignItems: "center", gap: 8, marginBottom: 8 }}>
          <button
            className="btn-sm"
            onClick={() =>
              onCameraParamChange(
                activeSlot,
                activeParam,
                Math.max(meta.min, Number((currentValue - meta.step).toFixed(2)))
              )
            }
          >
            −
          </button>
          <input
            type="range"
            min={meta.min}
            max={meta.max}
            step={meta.step}
            value={currentValue}
            onChange={(e) => onCameraParamChange(activeSlot, activeParam, Number(e.target.value))}
            style={{ flex: 1 }}
            aria-label={`${meta.label} для КАМ ${activeSlot}`}
          />
          <button
            className="btn-sm"
            onClick={() =>
              onCameraParamChange(
                activeSlot,
                activeParam,
                Math.min(meta.max, Number((currentValue + meta.step).toFixed(2)))
              )
            }
          >
            +
          </button>
          <span
            style={{
              minWidth: 64,
              textAlign: "right",
              fontFamily: "monospace",
              fontSize: 12,
              fontWeight: 700,
              color: "#e2e8f0",
            }}
          >
            {activeParam === "zoom" || activeParam === "ev"
              ? `${currentValue.toFixed(1)}${meta.unit}`
              : `${Math.round(currentValue)}${meta.unit}`}
          </span>
        </div>

        <div style={{ display: "flex", justifyContent: "space-between", alignItems: "center", fontSize: 10, color: "#94a3b8" }}>
          <span>Шов WS v0.2: <code>camera.control</code> ({Math.round(dialPercent)}%)</span>
          <button className="btn-sm" style={{ fontSize: 10 }} onClick={() => onResetCameraControls(activeSlot)}>
            Сброс
          </button>
        </div>
      </div>

      {/* 2. DSK Overlay Stack (Downstream Keyer) */}
      <div style={{ borderRight: "1px solid #1f2937", paddingRight: 12 }}>
        <div style={{ display: "flex", justifyContent: "space-between", alignItems: "center", marginBottom: 8 }}>
          <strong style={{ fontSize: 12, color: "#fde68a" }}>
            DSK-слои ({activeDskCount}/{dskLayers.length})
          </strong>
          <button
            className={`btn-sm ${cleanFeedActive ? "on" : ""}`}
            style={{
              fontSize: 10,
              background: cleanFeedActive ? "#b91c1c" : undefined,
              borderColor: cleanFeedActive ? "#ef4444" : undefined,
            }}
            onClick={onToggleCleanFeed}
          >
            {cleanFeedActive ? "CLEAN FEED: ВКЛ" : "Clean Feed [D]"}
          </button>
        </div>

        <div style={{ display: "flex", flexDirection: "column", gap: 4 }}>
          {dskLayers
            .slice()
            .sort((a, b) => b.zIndex - a.zIndex)
            .map((layer) => {
              const effectiveOn = !cleanFeedActive && layer.visible;
              return (
                <label
                  key={layer.id}
                  style={{
                    display: "flex",
                    alignItems: "center",
                    justifyContent: "space-between",
                    fontSize: 11,
                    padding: "3px 6px",
                    borderRadius: 6,
                    background: effectiveOn ? "rgba(34,197,94,0.12)" : "rgba(15,23,42,0.5)",
                    border: `1px solid ${effectiveOn ? "rgba(34,197,94,0.35)" : "#1f2937"}`,
                    cursor: "pointer",
                  }}
                >
                  <span style={{ display: "flex", alignItems: "center", gap: 6 }}>
                    <input
                      type="checkbox"
                      checked={layer.visible}
                      onChange={() => onToggleDskLayer(layer.id)}
                    />
                    <span style={{ opacity: cleanFeedActive ? 0.5 : 1 }}>{layer.label}</span>
                  </span>
                  <span style={{ fontFamily: "monospace", fontSize: 9, color: "#94a3b8" }}>
                    z:{layer.zIndex}
                  </span>
                </label>
              );
            })}
        </div>
      </div>

      {/* 3. Hardware Control Map / Hotkeys */}
      <div>
        <strong style={{ display: "block", fontSize: 12, color: "#86efac", marginBottom: 8 }}>
          Хоткеи пульта (активны)
        </strong>
        <div style={{ display: "grid", gridTemplateColumns: "auto 1fr", gap: "4px 8px", fontSize: 11, color: "#cbd5e1" }}>
          <kbd style={{ background: "#1e293b", padding: "1px 6px", borderRadius: 4, fontSize: 10 }}>1–4</kbd>
          <span>Выбрать КАМ 1–4 в PVW</span>
          <kbd style={{ background: "#1e293b", padding: "1px 6px", borderRadius: 4, fontSize: 10 }}>Space</kbd>
          <span>CUT (PVW → PGM)</span>
          <kbd style={{ background: "#1e293b", padding: "1px 6px", borderRadius: 4, fontSize: 10 }}>Enter</kbd>
          <span>MIX (переход 500 мс)</span>
          <kbd style={{ background: "#1e293b", padding: "1px 6px", borderRadius: 4, fontSize: 10 }}>G</kbd>
          <span>ГОЛ + Повтор + Клип</span>
          <kbd style={{ background: "#1e293b", padding: "1px 6px", borderRadius: 4, fontSize: 10 }}>D</kbd>
          <span>Clean Feed (все DSK)</span>
        </div>
        <div style={{ marginTop: 10, fontSize: 10, color: "#94a3b8", fontFamily: "monospace" }}>
          {lastHotkey ? `Последний: ${lastHotkey}` : "Нажмите 1–4, Space, Enter, G или D"}
        </div>
      </div>
    </div>
  );
}
