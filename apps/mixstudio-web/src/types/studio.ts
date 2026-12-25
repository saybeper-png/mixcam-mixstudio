import type {
  CameraRegisterPayload,
  Envelope,
  ErrorPayload,
  EventMarkPayload,
  FailoverPromotePayload,
  MessageType,
  ReplayReadyPayload,
  ReplayTriggerPayload,
  ScoreUpdatePayload,
  TallySetPayload,
  TelemetryReportPayload,
} from "@protocol";

export type {
  CameraRegisterPayload,
  Envelope,
  ErrorPayload,
  EventMarkPayload,
  FailoverPromotePayload,
  MessageType,
  ReplayReadyPayload,
  ReplayTriggerPayload,
  ScoreUpdatePayload,
  TallySetPayload,
  TelemetryReportPayload,
};

export type StudioTab = "switcher" | "wizard" | "replay" | "ocr" | "modules";

export type CameraViewKind = "wide" | "left" | "right" | "side";

export interface CameraSlotState {
  id: number;
  label: string;
  desc: string;
  fps: number;
  temp: number;
  bat: number;
  rtt: number;
  ntp: number;
  view: CameraViewKind;
  offline: boolean;
  real: boolean;
}

export interface MixerChannel {
  id: string;
  name: string;
  gain: number;
  mute: boolean;
  delayMs: number;
  role: "cam1" | "cam2" | "cam3" | "comm" | "master";
}

export interface MatchEventItem {
  tag: string;
  label: string;
  clock: string;
  period: number;
  cam: number;
}

export interface WsLogEntry {
  type: string;
  cls: string;
  json: string;
  time: string;
}

export interface SidelinePoint {
  x: number;
  y: number;
}

export interface ClipItem {
  name: string;
  size_bytes: number;
  url: string;
}
