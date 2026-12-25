/**
 * Architectural seam (ADR-006): unified hardware & keyboard control map.
 * Supports keyboard rebinding (persisted in localStorage) and reserves
 * MIDI CC / Note and Stream Deck trigger IDs for future external controllers.
 */

export type HardwareActionId =
  | "pvw_cam1"
  | "pvw_cam2"
  | "pvw_cam3"
  | "pvw_cam4"
  | "transition_cut"
  | "transition_mix"
  | "goal_replay"
  | "toggle_clean_feed";

export interface ControlBinding {
  action: HardwareActionId;
  label: string;
  key: string;         // KeyboardEvent.code (e.g. "Digit1", "Space", "Enter", "KeyG", "KeyD")
  midiNote?: number;   // Optional future MIDI note mapping (0..127)
  streamDeckId?: string;
}

const STORAGE_KEY = "mixcam_hardware_control_map_v1";

export const DEFAULT_CONTROL_BINDINGS: ControlBinding[] = [
  { action: "pvw_cam1", label: "PVW КАМ 1", key: "Digit1", midiNote: 36, streamDeckId: "cam_1" },
  { action: "pvw_cam2", label: "PVW КАМ 2", key: "Digit2", midiNote: 37, streamDeckId: "cam_2" },
  { action: "pvw_cam3", label: "PVW КАМ 3", key: "Digit3", midiNote: 38, streamDeckId: "cam_3" },
  { action: "pvw_cam4", label: "PVW КАМ 4", key: "Digit4", midiNote: 39, streamDeckId: "cam_4" },
  { action: "transition_cut", label: "CUT (PVW → PGM)", key: "Space", midiNote: 48, streamDeckId: "cut" },
  { action: "transition_mix", label: "MIX 500мс", key: "Enter", midiNote: 49, streamDeckId: "mix" },
  { action: "goal_replay", label: "ГОЛ + Повтор + Клип", key: "KeyG", midiNote: 50, streamDeckId: "goal" },
  { action: "toggle_clean_feed", label: "Clean Feed (все DSK)", key: "KeyD", midiNote: 51, streamDeckId: "clean" },
];

export function formatBindingKey(code: string): string {
  if (code.startsWith("Digit")) return code.replace("Digit", "");
  if (code.startsWith("Key")) return code.replace("Key", "");
  return code;
}

export function loadControlMap(): ControlBinding[] {
  try {
    const raw = window.localStorage.getItem(STORAGE_KEY);
    if (!raw) return DEFAULT_CONTROL_BINDINGS.map((b) => ({ ...b }));
    const parsed = JSON.parse(raw) as Partial<Record<HardwareActionId, string>>;
    return DEFAULT_CONTROL_BINDINGS.map((b) => ({
      ...b,
      key: typeof parsed[b.action] === "string" && parsed[b.action] ? (parsed[b.action] as string) : b.key,
    }));
  } catch {
    return DEFAULT_CONTROL_BINDINGS.map((b) => ({ ...b }));
  }
}

export function saveControlMap(bindings: ControlBinding[]): void {
  try {
    const map: Record<string, string> = {};
    for (const b of bindings) map[b.action] = b.key;
    window.localStorage.setItem(STORAGE_KEY, JSON.stringify(map));
  } catch {
    // Ignore storage quota/privacy errors
  }
}

export function rebindActionKey(
  bindings: ControlBinding[],
  action: HardwareActionId,
  newKeyCode: string
): ControlBinding[] {
  const updated = bindings.map((b) => (b.action === action ? { ...b, key: newKeyCode } : b));
  saveControlMap(updated);
  return updated;
}

export function resolveActionFromKeyboardEvent(
  bindings: ControlBinding[],
  event: KeyboardEvent
): HardwareActionId | null {
  if (event.ctrlKey || event.metaKey || event.altKey) return null;
  const target = event.target as HTMLElement | null;
  const tag = target?.tagName?.toLowerCase();
  if (tag === "input" || tag === "textarea" || tag === "select" || target?.isContentEditable) {
    return null;
  }
  const match = bindings.find((b) => b.key === event.code);
  return match ? match.action : null;
}
