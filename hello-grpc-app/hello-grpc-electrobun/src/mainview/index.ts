import { Electroview } from "electrobun/view";
import type {
  ConnectionSettings,
  HelloGrpcRPCSchema,
  RpcKind,
} from "../shared/rpc";

const rpc = Electroview.defineRPC<HelloGrpcRPCSchema>({
  maxRequestTime: 60_000,
  handlers: {
    requests: {},
    messages: {},
  },
});

const electroview = new Electroview({ rpc });

const hostInput = document.getElementById("host-input") as HTMLInputElement;
const portInput = document.getElementById("port-input") as HTMLInputElement;
const timeoutInput = document.getElementById("timeout-input") as HTMLInputElement;
const tlsCheckbox = document.getElementById("tls-checkbox") as HTMLInputElement;
const tlsFields = document.getElementById("tls-fields") as HTMLDivElement;
const tlsDomainInput = document.getElementById("tls-domain-input") as HTMLInputElement;
const certPathInput = document.getElementById("cert-path-input") as HTMLInputElement;
const endpointHint = document.getElementById("endpoint-hint") as HTMLDivElement;
const platformBadge = document.getElementById("platform-badge") as HTMLSpanElement;
const statusBadge = document.getElementById("status-badge") as HTMLSpanElement;
const logList = document.getElementById("log-list") as HTMLDivElement;
const logCount = document.getElementById("log-count") as HTMLSpanElement;

const actionButtons = [
  document.getElementById("btn-all") as HTMLButtonElement,
  document.getElementById("btn-unary") as HTMLButtonElement,
  document.getElementById("btn-server-stream") as HTMLButtonElement,
  document.getElementById("btn-client-stream") as HTMLButtonElement,
  document.getElementById("btn-bidi") as HTMLButtonElement,
  document.getElementById("btn-clear") as HTMLButtonElement,
];

let isRunning = false;
let entryCount = 0;

const RPC_LABELS: Record<RpcKind, string> = {
  unary: "Unary (Talk)",
  server_streaming: "Server Streaming (TalkOneAnswerMore)",
  client_streaming: "Client Streaming (TalkMoreAnswerOne)",
  bidirectional: "Bidirectional (TalkBidirectional)",
};

function nowStamp(): string {
  const d = new Date();
  const hh = String(d.getHours()).padStart(2, "0");
  const mm = String(d.getMinutes()).padStart(2, "0");
  const ss = String(d.getSeconds()).padStart(2, "0");
  const ms = String(d.getMilliseconds()).padStart(3, "0");
  return `${hh}:${mm}:${ss}.${ms}`;
}

function setStatus(state: "idle" | "running" | "ok" | "err", text: string): void {
  statusBadge.textContent = text;
  statusBadge.className =
    state === "ok"
      ? "badge badge-ok"
      : state === "running"
        ? "badge badge-busy"
        : state === "err"
          ? "badge badge-err"
          : "badge";
}

function setControlsDisabled(disabled: boolean): void {
  isRunning = disabled;
  for (const btn of actionButtons) {
    btn.disabled = disabled;
  }
  hostInput.disabled = disabled;
  portInput.disabled = disabled;
  timeoutInput.disabled = disabled;
  tlsCheckbox.disabled = disabled;
  tlsDomainInput.disabled = disabled;
  certPathInput.disabled = disabled;
}

function appendLog(level: "INFO" | "REQ" | "RES" | "ERR", message: string): void {
  if (entryCount === 0) {
    logList.innerHTML = "";
  }
  entryCount += 1;
  logCount.textContent = `${entryCount} entries`;

  const row = document.createElement("div");
  row.className = "log-row";

  const timeEl = document.createElement("span");
  timeEl.className = "log-time";
  timeEl.textContent = nowStamp();

  const tagEl = document.createElement("span");
  tagEl.className = `log-tag tag-${level.toLowerCase()}`;
  tagEl.textContent = level;

  const msgEl = document.createElement("span");
  msgEl.textContent = message;

  row.append(timeEl, tagEl, msgEl);
  logList.appendChild(row);
  logList.scrollTop = logList.scrollHeight;
}

function updateEndpointPreview(): void {
  const scheme = tlsCheckbox.checked ? "https" : "http";
  const host = hostInput.value.trim() || "localhost";
  const port = portInput.value.trim() || "9996";
  endpointHint.textContent = `Target: ${scheme}://${host}:${port}`;
  tlsFields.classList.toggle("hidden", !tlsCheckbox.checked);
}

function readSettings(): ConnectionSettings {
  const host = hostInput.value.trim();
  const port = Number.parseInt(portInput.value.trim(), 10);
  const timeoutSeconds = Number.parseInt(timeoutInput.value.trim(), 10);
  if (!host) {
    throw new Error("Server host cannot be empty");
  }
  if (!Number.isInteger(port) || port < 1 || port > 65535) {
    throw new Error("Port must be an integer between 1 and 65535");
  }
  if (!Number.isInteger(timeoutSeconds) || timeoutSeconds <= 0) {
    throw new Error("Timeout must be a positive integer");
  }
  return {
    host,
    port,
    useTls: tlsCheckbox.checked,
    tlsDomain: tlsDomainInput.value.trim(),
    certBasePath: certPathInput.value.trim(),
    timeoutSeconds,
  };
}

async function triggerRpcs(kinds: RpcKind[]): Promise<void> {
  if (isRunning) return;

  let settings: ConnectionSettings;
  try {
    settings = readSettings();
  } catch (err) {
    setStatus("err", "Error");
    appendLog("ERR", err instanceof Error ? err.message : String(err));
    return;
  }

  setControlsDisabled(true);
  setStatus("running", "Running...");
  const scheme = settings.useTls ? "https" : "http";
  appendLog("INFO", `Connecting to ${scheme}://${settings.host}:${settings.port} ...`);

  try {
    const result = await electroview.rpc!.request.runRpcs({ settings, kinds });
    if (result.error) {
      setStatus("err", "Error");
      appendLog("ERR", result.error);
      return;
    }

    for (const entry of result.entries) {
      const label = RPC_LABELS[entry.kind];
      if (entry.requestSummary) {
        appendLog("REQ", `[${label}] ${entry.requestSummary}`);
      } else {
        appendLog("REQ", `[${label}]`);
      }

      if (entry.error) {
        appendLog("ERR", entry.error);
      } else if (entry.formatted.length === 1) {
        appendLog("RES", entry.formatted[0]);
      } else {
        entry.formatted.forEach((line, idx) => {
          appendLog("RES", `#${idx + 1} ${line}`);
        });
      }
    }

    setStatus(result.ok ? "ok" : "err", result.ok ? "Success" : "Error");
  } catch (err) {
    setStatus("err", "Error");
    appendLog("ERR", err instanceof Error ? err.message : String(err));
  } finally {
    setControlsDisabled(false);
  }
}

hostInput.addEventListener("input", updateEndpointPreview);
portInput.addEventListener("input", updateEndpointPreview);
tlsCheckbox.addEventListener("change", updateEndpointPreview);

actionButtons[0].addEventListener("click", () =>
  triggerRpcs(["unary", "server_streaming", "client_streaming", "bidirectional"]),
);
actionButtons[1].addEventListener("click", () => triggerRpcs(["unary"]));
actionButtons[2].addEventListener("click", () => triggerRpcs(["server_streaming"]));
actionButtons[3].addEventListener("click", () => triggerRpcs(["client_streaming"]));
actionButtons[4].addEventListener("click", () => triggerRpcs(["bidirectional"]));
actionButtons[5].addEventListener("click", () => {
  entryCount = 0;
  logCount.textContent = "0 entries";
  logList.innerHTML =
    '<div class="log-empty">Start any hello-grpc server on port 9996, then click "Run All 4 RPCs".</div>';
  setStatus("idle", "Ready");
});

async function bootstrap(): Promise<void> {
  updateEndpointPreview();
  try {
    const info = await electroview.rpc!.request.getAppInfo(undefined);
    platformBadge.textContent = `${info.os} / ${info.arch} · ${info.runtime}`;
    hostInput.value = info.defaults.host;
    portInput.value = String(info.defaults.port);
    timeoutInput.value = String(info.defaults.timeoutSeconds);
    tlsCheckbox.checked = info.defaults.useTls;
    tlsDomainInput.value = info.defaults.tlsDomain;
    certPathInput.value = info.defaults.certBasePath;
    updateEndpointPreview();
  } catch {
    platformBadge.textContent = "Electrobun Webview";
  }
}

void bootstrap();
