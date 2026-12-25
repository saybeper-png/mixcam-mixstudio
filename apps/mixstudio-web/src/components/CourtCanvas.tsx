import { useEffect, useRef } from "react";
import type { CameraSlotState } from "../types/studio";

export function fmtTimecode(t: number): string {
  const sec = Math.max(0, Math.floor(t));
  const h = Math.floor(sec / 3600) % 24;
  const m = Math.floor((sec % 3600) / 60);
  const s = sec % 60;
  const f = Math.floor((t - sec) * 60);
  return `${String(h).padStart(2, "0")}:${String(m).padStart(2, "0")}:${String(s).padStart(2, "0")}:${String(f).padStart(2, "0")}`;
}

export function drawCamFrame(
  ctx: CanvasRenderingContext2D,
  w: number,
  h: number,
  cam: CameraSlotState,
  t: number,
  ducking: boolean,
  isMonitor: boolean
): void {
  if (cam.offline) {
    ctx.fillStyle = "#111827";
    ctx.fillRect(0, 0, w, h);
    ctx.fillStyle = "#f59e0b";
    ctx.font = `bold ${Math.round(h * 0.11)}px sans-serif`;
    ctx.textAlign = "center";
    ctx.fillText("НЕТ СИГНАЛА SRT", w / 2, h / 2 - 4);
    ctx.fillStyle = "#94a3b8";
    ctx.font = `${Math.round(h * 0.065)}px monospace`;
    ctx.fillText("Ожидание reconnect...", w / 2, h / 2 + h * 0.12);
    ctx.textAlign = "left";
    return;
  }

  const grad = ctx.createLinearGradient(0, 0, 0, h);
  if (cam.view === "side") {
    grad.addColorStop(0, "#102138");
    grad.addColorStop(1, "#0b1728");
  } else {
    grad.addColorStop(0, "#164e63");
    grad.addColorStop(1, "#0e3a4c");
  }
  ctx.fillStyle = grad;
  ctx.fillRect(0, 0, w, h);

  if (cam.view === "side") {
    ctx.strokeStyle = "rgba(56,189,248,0.28)";
    ctx.lineWidth = 2;
    ctx.strokeRect(w * 0.08, h * 0.14, w * 0.84, h * 0.72);
    ctx.strokeStyle = ducking ? "#22c55e" : "#38bdf8";
    ctx.lineWidth = 2.5;
    ctx.beginPath();
    for (let x = w * 0.18; x <= w * 0.82; x += 6) {
      const amp = (ducking ? 22 : 9) * (h / 180);
      const y = h * 0.56 + Math.sin(t * 7 + x * 0.06) * Math.sin(x * 0.015) * amp;
      if (x === w * 0.18) ctx.moveTo(x, y);
      else ctx.lineTo(x, y);
    }
    ctx.stroke();
    ctx.fillStyle = "#e2e8f0";
    ctx.font = `bold ${Math.round(h * 0.085)}px sans-serif`;
    ctx.fillText(ducking ? "🎙 В ЭФИРЕ КОММЕНТАТОР" : "КАМ 4 · КОММЕНТАТОР", w * 0.12, h * 0.30);
  } else {
    ctx.save();
    if (cam.view === "left") {
      ctx.translate(w * 0.18, h * 0.04);
      ctx.scale(1.32, 1.05);
    } else if (cam.view === "right") {
      ctx.translate(-w * 0.48, h * 0.04);
      ctx.scale(1.32, 1.05);
    }
    const padX = w * 0.08;
    const padY = h * 0.14;
    const cw = w * 0.84;
    const ch = h * 0.72;
    ctx.fillStyle = "#0f5c73";
    ctx.fillRect(padX, padY, cw, ch);
    ctx.strokeStyle = "rgba(248,250,252,0.78)";
    ctx.lineWidth = Math.max(1.2, w * 0.004);
    ctx.strokeRect(padX, padY, cw, ch);
    ctx.beginPath();
    ctx.moveTo(padX + cw / 2, padY);
    ctx.lineTo(padX + cw / 2, padY + ch);
    ctx.stroke();
    ctx.beginPath();
    ctx.arc(padX + cw / 2, padY + ch / 2, ch * 0.18, 0, Math.PI * 2);
    ctx.stroke();
    ctx.beginPath();
    ctx.arc(padX, padY + ch / 2, ch * 0.28, -Math.PI / 2, Math.PI / 2);
    ctx.stroke();
    ctx.beginPath();
    ctx.arc(padX + cw, padY + ch / 2, ch * 0.28, Math.PI / 2, -Math.PI / 2);
    ctx.stroke();

    for (let i = 0; i < 5; i++) {
      const hx = padX + cw * (0.14 + i * 0.12 + 0.06 * Math.sin(t * (0.7 + i * 0.12) + i));
      const hy = padY + ch * (0.22 + (i % 3) * 0.26 + 0.08 * Math.cos(t * 0.9 + i * 1.3));
      ctx.fillStyle = "#fff";
      ctx.beginPath();
      ctx.arc(hx, hy, Math.max(3.5, w * 0.012), 0, Math.PI * 2);
      ctx.fill();
      ctx.strokeStyle = "#0284c7";
      ctx.lineWidth = 1.5;
      ctx.stroke();

      const ax = padX + cw * (0.86 - i * 0.12 + 0.06 * Math.cos(t * (0.65 + i * 0.14) + i));
      const ay = padY + ch * (0.78 - (i % 3) * 0.26 + 0.08 * Math.sin(t * 0.85 + i * 1.1));
      ctx.fillStyle = "#ef4444";
      ctx.beginPath();
      ctx.arc(ax, ay, Math.max(3.5, w * 0.012), 0, Math.PI * 2);
      ctx.fill();
      ctx.strokeStyle = "#fecaca";
      ctx.lineWidth = 1.2;
      ctx.stroke();
    }

    const bx = padX + cw * (0.5 + 0.36 * Math.sin(t * 0.95));
    const by = padY + ch * (0.5 + 0.3 * Math.cos(t * 1.42));
    ctx.fillStyle = "#facc15";
    ctx.beginPath();
    ctx.arc(bx, by, Math.max(3, w * 0.0095), 0, Math.PI * 2);
    ctx.fill();
    ctx.strokeStyle = "#0f172a";
    ctx.lineWidth = 1;
    ctx.stroke();
    ctx.restore();
  }

  ctx.fillStyle = "rgba(15,23,42,0.72)";
  ctx.fillRect(w - w * 0.3, h - h * 0.13, w * 0.28, h * 0.1);
  ctx.fillStyle = "#f1f5f9";
  ctx.font = `bold ${Math.max(9, Math.round(h * 0.052))}px monospace`;
  ctx.fillText(fmtTimecode(t), w - w * 0.285, h - h * 0.058);

  if (isMonitor) {
    ctx.fillStyle = "rgba(15,23,42,0.68)";
    ctx.fillRect(10, h - 26, 175, 18);
    ctx.fillStyle = "#94a3b8";
    ctx.font = "bold 10px monospace";
    ctx.fillText(`${cam.label} · ${cam.fps.toFixed(0)}fps · ${cam.temp.toFixed(1)}°C`, 16, h - 13);
  }
}

interface CourtCanvasProps {
  cam: CameraSlotState;
  width: number;
  height: number;
  ducking: boolean;
  isMonitor?: boolean;
  stream?: MediaStream | null;
}

export function CourtCanvas({ cam, width, height, ducking, isMonitor = false, stream = null }: CourtCanvasProps) {
  const canvasRef = useRef<HTMLCanvasElement | null>(null);
  const videoRef = useRef<HTMLVideoElement | null>(null);

  useEffect(() => {
    if (videoRef.current) {
      videoRef.current.srcObject = stream;
    }
  }, [stream]);

  useEffect(() => {
    if (stream) return;
    let rafId = 0;
    const start = performance.now();
    const render = (now: number) => {
      const cv = canvasRef.current;
      if (cv && !document.hidden) {
        const ctx = cv.getContext("2d");
        if (ctx) {
          drawCamFrame(ctx, cv.width, cv.height, cam, (now - start) / 1000, ducking, isMonitor);
        }
      }
      rafId = requestAnimationFrame(render);
    };
    rafId = requestAnimationFrame(render);
    return () => cancelAnimationFrame(rafId);
  }, [cam, ducking, isMonitor, stream]);

  return (
    <>
      <canvas
        ref={canvasRef}
        width={width}
        height={height}
        style={{
          width: "100%",
          height: "100%",
          display: "block",
          objectFit: "contain",
        }}
      />
      <video
        ref={videoRef}
        className={stream ? "" : "hidden"}
        autoPlay
        muted
        playsInline
        style={{
          width: "100%",
          height: "100%",
          display: stream ? "block" : "none",
          objectFit: "cover",
        }}
      />
    </>
  );
}
