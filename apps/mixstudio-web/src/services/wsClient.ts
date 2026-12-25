import type { Envelope, MessageType } from "../types/studio";

export function makeUuid(): string {
  if (typeof window !== "undefined" && window.crypto?.randomUUID) {
    return window.crypto.randomUUID();
  }
  return "xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx".replace(/[xy]/g, (c) => {
    const r = (Math.random() * 16) | 0;
    return (c === "x" ? r : (r & 0x3) | 0x8).toString(16);
  });
}

export function defaultWsUrl(): string {
  if (typeof window !== "undefined" && (window.location.protocol === "http:" || window.location.protocol === "https:")) {
    const scheme = window.location.protocol === "https:" ? "wss" : "ws";
    return `${scheme}://${window.location.host}/ws/v1`;
  }
  return "ws://localhost:8080/ws/v1";
}

export function buildWsUrlWithToken(baseUrl: string, token: string): string {
  if (!token || baseUrl.includes("token=")) return baseUrl;
  const sep = baseUrl.includes("?") ? "&" : "?";
  return `${baseUrl}${sep}token=${encodeURIComponent(token)}`;
}

export function redactEnvelopeForLog<T extends MessageType, P>(msg: Envelope<T, P>): Envelope<T, P> {
  return {
    ...msg,
    token: msg.token ? "<redacted>" : "",
  };
}
