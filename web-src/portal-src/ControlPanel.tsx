"use client";

import { useCallback, useEffect, useMemo, useRef, useState } from "react";

type Job = {
  action: string;
  exitCode: number | null;
  log: string;
  running: boolean;
  startedAt: string | null;
};

type OutputFile = {
  modified: string;
  name: string;
  size: string;
  url: string;
};

type UploadedFrame = {
  height: number;
  id: string;
  name: string;
  size: string;
  url: string;
  width: number;
};

type StudioStatus = {
  activeProcesses: number;
  binaryReady: boolean;
  diskFree: string;
  engineReady: boolean;
  ffmpegReady: boolean;
  hfReady: boolean;
  machine: string;
  memory: string;
  metalMessage: string;
  metalReady: boolean;
  metalStatus: "not-configured" | "ready" | "unavailable" | "unknown";
  modelComplete: boolean;
  modelSize: string;
  outputs: OutputFile[];
  repoReady: boolean;
  job: Job;
};

const EMPTY_JOB: Job = {
  action: "idle",
  exitCode: null,
  log: "",
  running: false,
  startedAt: null,
};

const FALLBACK_STATUS: StudioStatus = {
  activeProcesses: 0,
  binaryReady: false,
  diskFree: "—",
  engineReady: false,
  ffmpegReady: false,
  hfReady: false,
  machine: "Apple Silicon",
  memory: "—",
  metalMessage: "尚未檢查 Metal",
  metalReady: false,
  metalStatus: "unknown",
  modelComplete: false,
  modelSize: "—",
  outputs: [],
  repoReady: false,
  job: EMPTY_JOB,
};

const ACTION_LABELS: Record<string, string> = {
  cleanup: "清除中",
  deploy: "部署中",
  generate: "生成中",
  idle: "待命",
};

const DURATION_OPTIONS = [
  { frames: 22, label: "0.92 秒", note: "22 幀 · 建議" },
  { frames: 39, label: "1.63 秒", note: "39 幀" },
  { frames: 56, label: "2.33 秒", note: "56 幀" },
  { frames: 107, label: "4.46 秒", note: "107 幀" },
  { frames: 243, label: "10.13 秒", note: "243 幀" },
  { frames: 362, label: "15.08 秒", note: "362 幀 · 上限" },
] as const;

export function ControlPanel() {
  const [status, setStatus] = useState<StudioStatus>(FALLBACK_STATUS);
  const [connected, setConnected] = useState(false);
  const [sourceMode, setSourceMode] = useState<"text" | "image">("text");
  const [mode, setMode] = useState<"preview" | "balanced">("preview");
  const [frames, setFrames] = useState(22);
  const [prompt, setPrompt] = useState("");
  const [firstFrame, setFirstFrame] = useState<UploadedFrame | null>(null);
  const [lastFrame, setLastFrame] = useState<UploadedFrame | null>(null);
  const [uploading, setUploading] = useState<"first" | "last" | null>(null);
  const [licenseAccepted, setLicenseAccepted] = useState(false);
  const [cleanupConfirm, setCleanupConfirm] = useState("");
  const [toast, setToast] = useState<{ message: string; error?: boolean } | null>(null);
  const logRef = useRef<HTMLPreElement>(null);

  const notify = useCallback((message: string, error = false) => {
    setToast({ message, error });
    window.setTimeout(() => setToast(null), 3600);
  }, []);

  const refresh = useCallback(async () => {
    try {
      const response = await fetch("/api/status", { cache: "no-store" });
      if (!response.ok) throw new Error("status unavailable");
      const next = (await response.json()) as StudioStatus;
      setStatus(next);
      setConnected(true);
    } catch {
      setConnected(false);
    }
  }, []);

  useEffect(() => {
    void refresh();
    const timer = window.setInterval(() => void refresh(), 1800);
    return () => window.clearInterval(timer);
  }, [refresh]);

  useEffect(() => {
    if (logRef.current) logRef.current.scrollTop = logRef.current.scrollHeight;
  }, [status.job.log]);

  const runAction = useCallback(
    async (action: string, payload: Record<string, unknown> = {}) => {
      try {
        const response = await fetch("/api/action", {
          method: "POST",
          headers: { "Content-Type": "application/json", "X-H3-Control": "local" },
          body: JSON.stringify({ action, ...payload }),
        });
        const result = (await response.json()) as { error?: string; message?: string };
        if (!response.ok) throw new Error(result.error || "操作失敗");
        notify(result.message || "操作已開始");
        await refresh();
      } catch (error) {
        notify(error instanceof Error ? error.message : "操作失敗", true);
      }
    },
    [notify, refresh],
  );

  const ready = status.repoReady && status.engineReady && status.ffmpegReady;
  const busy = status.job.running;
  const characterCount = prompt.trim().length;
  const selectedDuration = DURATION_OPTIONS.find((option) => option.frames === frames) ?? DURATION_OPTIONS[0];

  const uploadFrame = useCallback(
    async (slot: "first" | "last", file: File) => {
      if (!(["image/png", "image/jpeg"] as string[]).includes(file.type)) {
        notify("只接受 PNG 或 JPEG 圖片", true);
        return;
      }
      if (file.size > 20 * 1024 * 1024) {
        notify("圖片不可超過 20 MB", true);
        return;
      }
      setUploading(slot);
      try {
        const form = new FormData();
        form.append("file", file);
        const response = await fetch("/api/upload", {
          method: "POST",
          headers: { "X-H3-Control": "local" },
          body: form,
        });
        const result = (await response.json()) as {
          error?: string;
          file?: UploadedFrame;
          message?: string;
        };
        if (!response.ok || !result.file) throw new Error(result.error || "圖片載入失敗");

        const previous = slot === "first" ? firstFrame : lastFrame;
        if (slot === "first") setFirstFrame(result.file);
        else setLastFrame(result.file);
        notify(slot === "first" ? "首幀圖片已載入" : "尾幀圖片已載入");

        if (previous) {
          void fetch("/api/upload/delete", {
            method: "POST",
            headers: { "Content-Type": "application/json", "X-H3-Control": "local" },
            body: JSON.stringify({ id: previous.id }),
          });
        }
      } catch (error) {
        notify(error instanceof Error ? error.message : "圖片載入失敗", true);
      } finally {
        setUploading(null);
      }
    },
    [firstFrame, lastFrame, notify],
  );

  const removeFrame = useCallback(
    async (slot: "first" | "last") => {
      const frame = slot === "first" ? firstFrame : lastFrame;
      if (!frame) return;
      try {
        const response = await fetch("/api/upload/delete", {
          method: "POST",
          headers: { "Content-Type": "application/json", "X-H3-Control": "local" },
          body: JSON.stringify({ id: frame.id }),
        });
        const result = (await response.json()) as { error?: string };
        if (!response.ok) throw new Error(result.error || "無法移除圖片");
        if (slot === "first") setFirstFrame(null);
        else setLastFrame(null);
      } catch (error) {
        notify(error instanceof Error ? error.message : "無法移除圖片", true);
      }
    },
    [firstFrame, lastFrame, notify],
  );
  const jobLabel = status.job.running
    ? ACTION_LABELS[status.job.action] || "執行中"
    : status.job.exitCode === 0
      ? "已完成"
      : status.job.exitCode === null
        ? "待命"
        : "發生錯誤";

  const systemLabel = useMemo(() => {
    if (!connected) return "控制服務離線";
    if (busy) return "本機工作進行中";
    if (ready) return "已就緒，可開始生成";
    if (status.binaryReady && status.modelComplete && status.metalStatus === "unavailable") return "控制服務需要重新啟動";
    return "尚需完成部署";
  }, [busy, connected, ready, status.binaryReady, status.metalStatus, status.modelComplete]);

  return (
    <main className="studio-shell">
      <header className="studio-header">
        <div className="brand-lockup">
          <div className="brand-mark" aria-hidden="true">H3</div>
          <div className="brand-copy">
            <strong>H3 Local Studio</strong>
            <span>Apple Silicon control room</span>
          </div>
        </div>
        <div className="header-actions">
          <div className={`connection-pill ${connected ? "online" : ""}`}>
            <i className="status-dot" aria-hidden="true" />
            <span>{systemLabel}</span>
          </div>
          <button className="quiet-button" type="button" onClick={() => void refresh()}>
            重新整理
          </button>
        </div>
      </header>

      <div className="studio-grid">
        <section className="workspace-column">
          <article className="hero-card">
            <p className="eyebrow">Native video + stereo audio</p>
            <h1>把想像交給你的 <em>Mac</em>。</h1>
            <p className="hero-summary">
              從文字構想到靜態圖片動畫，模型部署、硬體檢查與影片生成都留在這台 Apple Silicon 上完成。
              預設採用 32 GB 安全設定與 SSD 串流，不把工作送往遠端服務。
            </p>
            <div className="hero-meta" aria-label="執行環境摘要">
              <span className="meta-chip">{status.machine}</span>
              <span className="meta-chip">{status.memory} unified memory</span>
              <span className="meta-chip">FL2VA · BF16</span>
              <span className="meta-chip">24 FPS · Stereo</span>
            </div>
          </article>

          <article className="panel-card">
            <div className="panel-heading">
              <div>
                <h2>本機狀態</h2>
                <p>控制台每幾秒自動更新，不需要手動重啟。</p>
              </div>
              <span className="step-badge">01</span>
            </div>
            <div className="status-grid">
              <StatusTile label="模型" value={status.modelComplete ? "完整就緒" : "尚未完成"} detail={status.modelSize} good={status.modelComplete} />
              <StatusTile label="推論引擎" value={status.metalReady ? "Metal 已連線" : status.binaryReady ? "Metal 不可用" : "待編譯"} detail={status.metalMessage} good={status.metalReady} />
              <StatusTile label="媒體工具" value={status.ffmpegReady ? "FFmpeg 就緒" : "需要安裝"} detail={status.hfReady ? "hf CLI 就緒" : "hf CLI 未就緒"} good={status.ffmpegReady && status.hfReady} />
              <StatusTile label="磁碟" value={status.diskFree} detail="目前可用空間" good={status.diskFree !== "—"} />
            </div>
          </article>

          <article className="panel-card">
            <div className="panel-heading">
              <div>
                <h2>開始生成</h2>
                <p>描述主體、動作、場景、鏡頭、光線與希望出現的聲音。</p>
              </div>
              <span className="step-badge">02</span>
            </div>
            <div className="source-switch" role="tablist" aria-label="影片輸入方式">
              <button className={sourceMode === "text" ? "active" : ""} type="button" role="tab" aria-selected={sourceMode === "text"} onClick={() => setSourceMode("text")}>文字生成</button>
              <button className={sourceMode === "image" ? "active" : ""} type="button" role="tab" aria-selected={sourceMode === "image"} onClick={() => setSourceMode("image")}>圖片動畫</button>
            </div>
            {connected && status.binaryReady && status.modelComplete && status.metalStatus === "unavailable" ? (
              <div className="runtime-warning" role="alert">
                <strong>控制服務目前無法使用 Metal</strong>
                <span>請雙擊「H3-開啟控制台.command」；它會停止錯誤服務並用 macOS Terminal 原生重啟。</span>
              </div>
            ) : null}
            {sourceMode === "image" ? (
              <div className="frame-workspace">
                <FrameUpload
                  label="首幀圖片"
                  frame={firstFrame}
                  busy={busy}
                  uploading={uploading === "first"}
                  onChoose={(file) => void uploadFrame("first", file)}
                  onRemove={() => void removeFrame("first")}
                />
                <div className="frame-connector" aria-hidden="true"><span>→</span></div>
                <FrameUpload
                  label="尾幀圖片"
                  optional
                  frame={lastFrame}
                  busy={busy}
                  uploading={uploading === "last"}
                  onChoose={(file) => void uploadFrame("last", file)}
                  onRemove={() => void removeFrame("last")}
                />
                <div className="frame-guidance">
                  <strong>FL2VA 畫面錨點</strong>
                  <span>首幀必填；尾幀可選。圖片只會複製到這台 Mac 的本機暫存空間。</span>
                </div>
              </div>
            ) : null}
            <div className="generator-layout">
              <div>
                <label className="field-label" htmlFor="prompt">
                  <span>影片提示詞</span>
                  <span>{characterCount} / 4000</span>
                </label>
                <textarea
                  id="prompt"
                  className="prompt-input"
                  maxLength={4000}
                  value={prompt}
                  onChange={(event) => setPrompt(event.target.value)}
                  placeholder={sourceMode === "image" ? "例如：人物緩慢轉頭看向鏡頭，頭髮隨微風飄動。鏡頭穩定，保留原有臉部與服裝細節。" : "例如：一隻紅狐在清晨的雪地松林中緩慢前行。中景追蹤鏡頭，寫實毛髮，冷色環境光，遠處有柔和風聲與踩雪聲。"}
                />
              </div>
              <div>
                <span className="field-label">生成模式</span>
                <div className="mode-stack" role="radiogroup" aria-label="生成模式">
                  <button className={`mode-option ${mode === "preview" ? "active" : ""}`} type="button" role="radio" aria-checked={mode === "preview"} onClick={() => setMode("preview")}>
                    <strong>快速預覽</strong>
                    <span>256² · 4 steps<br />最適合 M1 / 32 GB 試作</span>
                  </button>
                  <button className={`mode-option ${mode === "balanced" ? "active" : ""}`} type="button" role="radio" aria-checked={mode === "balanced"} onClick={() => setMode("balanced")}>
                    <strong>平衡品質</strong>
                    <span>512² · 20 steps<br />品質較高、耗時明顯增加</span>
                  </button>
                </div>
                <div className="duration-control">
                  <label htmlFor="duration">影片時長</label>
                  <select id="duration" value={frames} disabled={busy} onChange={(event) => setFrames(Number(event.target.value))}>
                    {DURATION_OPTIONS.map((option) => (
                      <option value={option.frames} key={option.frames}>{option.label} · {option.note}</option>
                    ))}
                  </select>
                  <small>24 FPS · 實際 {selectedDuration.note}</small>
                  {frames >= 107 ? <p>長片會大幅增加運算時間與 SSD 讀取量；M1／32 GB 建議先用快速預覽。</p> : null}
                </div>
                <button
                  className="primary-button"
                  type="button"
                  disabled={!ready || busy || uploading !== null || characterCount === 0 || (sourceMode === "image" && !firstFrame)}
                  onClick={() => void runAction("generate", {
                    mode,
                    frames,
                    prompt: prompt.trim(),
                    firstFrame: sourceMode === "image" ? firstFrame?.id : undefined,
                    lastFrame: sourceMode === "image" ? lastFrame?.id : undefined,
                  })}
                >
                  {busy ? "目前有工作進行中" : uploading ? "正在載入圖片" : sourceMode === "image" ? "生成圖片動畫" : "生成影片"}
                </button>
              </div>
            </div>
          </article>
        </section>

        <aside className="side-column">
          <article className="panel-card">
            <div className="panel-heading">
              <div>
                <h3>一鍵部署</h3>
                <p>安裝依賴、續傳模型、編譯並檢查 Metal。</p>
              </div>
              <span className="step-badge">A</span>
            </div>
            <div className="setup-list">
              <div className="setup-row"><span>原始碼</span><strong>{status.repoReady ? "READY" : "MISSING"}</strong></div>
              <div className="setup-row"><span>FL2VA 模型</span><strong>{status.modelComplete ? status.modelSize : "DOWNLOAD"}</strong></div>
              <div className="setup-row"><span>低記憶體模式</span><strong>SSD STREAM</strong></div>
            </div>
            <label className="license-check">
              <input type="checkbox" checked={licenseAccepted} onChange={(event) => setLicenseAccepted(event.target.checked)} />
              <span>我已閱讀 MiniMax H3 Community License，使用地符合授權範圍。</span>
            </label>
            <button className="primary-button lime" type="button" disabled={busy || !licenseAccepted} onClick={() => void runAction("deploy", { licenseAccepted })}>
              {ready ? "重新檢查部署" : "部署 H3"}
            </button>
          </article>

          <article className="panel-card activity-card">
            <div className="panel-heading">
              <div>
                <h3>工作紀錄</h3>
                <p>{status.job.startedAt ? `開始於 ${status.job.startedAt}` : "等待下一個本機工作"}</p>
              </div>
              <span className={`job-state ${status.job.running ? "running" : ""}`}>{jobLabel}</span>
            </div>
            <pre className="terminal-log" ref={logRef} aria-live="polite">
              {status.job.log || <span className="terminal-empty">$ H3 Local Studio ready_</span>}
            </pre>
            <div className="activity-actions">
              <button className="quiet-button" type="button" disabled={!busy} onClick={() => void runAction("stop")}>停止目前工作</button>
              <button className="quiet-button" type="button" onClick={() => void runAction("reveal")}>打開輸出資料夾</button>
            </div>
          </article>

          <article className="panel-card">
            <div className="panel-heading">
              <div>
                <h3>最近輸出</h3>
                <p>完成的 MP4 會出現在這裡。</p>
              </div>
              <span className="step-badge">B</span>
            </div>
            <div className="outputs-list">
              {status.outputs.length ? status.outputs.slice(0, 4).map((output) => (
                <div className="output-row" key={output.name}>
                  <div><strong>{output.name}</strong><small>{output.size} · {output.modified}</small></div>
                  <a href={output.url} target="_blank" rel="noreferrer">播放</a>
                </div>
              )) : <div className="empty-list">尚未生成影片</div>}
            </div>
          </article>

          <article className="panel-card danger-card">
            <div className="panel-heading">
              <div>
                <h3>清除 H3 資料</h3>
                <p>永久刪除模型、未完成下載、輸出與編譯產物。</p>
              </div>
              <span className="step-badge">!</span>
            </div>
            <p className="danger-note">預設保留原始碼、Homebrew 工具、登入憑證與其他模型。這個動作無法從垃圾桶復原。</p>
            <input className="confirm-input" value={cleanupConfirm} onChange={(event) => setCleanupConfirm(event.target.value)} placeholder="輸入 DELETE H3" aria-label="清除確認字串" />
            <button className="danger-button" type="button" disabled={busy || cleanupConfirm !== "DELETE H3"} onClick={() => void runAction("cleanup", { confirmation: cleanupConfirm })}>
              永久清除 H3 資料
            </button>
          </article>
        </aside>
      </div>

      {toast ? <div className={`toast ${toast.error ? "error" : ""}`} role="status">{toast.message}</div> : null}
    </main>
  );
}

function StatusTile({ label, value, detail, good }: { label: string; value: string; detail: string; good: boolean }) {
  return (
    <div className={`status-tile ${good ? "good" : "warn"}`}>
      <span>{label}</span>
      <strong>{value}</strong>
      <small>{detail}</small>
    </div>
  );
}

function FrameUpload({
  busy,
  frame,
  label,
  onChoose,
  onRemove,
  optional = false,
  uploading,
}: {
  busy: boolean;
  frame: UploadedFrame | null;
  label: string;
  onChoose: (file: File) => void;
  onRemove: () => void;
  optional?: boolean;
  uploading: boolean;
}) {
  const inputRef = useRef<HTMLInputElement>(null);

  const selectFile = (file?: File) => {
    if (file && !busy && !uploading) onChoose(file);
  };

  return (
    <div className={`frame-upload ${frame ? "filled" : ""}`}>
      <div className="frame-upload-heading">
        <strong>{label}</strong>
        <span>{optional ? "選填" : "必填"}</span>
      </div>
      <input
        ref={inputRef}
        className="visually-hidden"
        type="file"
        accept="image/png,image/jpeg"
        disabled={busy || uploading}
        onChange={(event) => {
          selectFile(event.target.files?.[0]);
          event.currentTarget.value = "";
        }}
      />
      <button
        className="frame-dropzone"
        type="button"
        disabled={busy || uploading}
        onClick={() => inputRef.current?.click()}
        onDragOver={(event) => event.preventDefault()}
        onDrop={(event) => {
          event.preventDefault();
          selectFile(event.dataTransfer.files?.[0]);
        }}
      >
        {frame ? (
          <>
            <img src={frame.url} alt={`${label}預覽`} />
            <span className="frame-change">點選更換圖片</span>
          </>
        ) : (
          <span className="frame-empty">
            <b>{uploading ? "載入中…" : "+"}</b>
            <strong>{uploading ? "正在檢查圖片" : "選擇或拖入圖片"}</strong>
            <small>PNG / JPEG · 最大 20 MB</small>
          </span>
        )}
      </button>
      {frame ? (
        <div className="frame-file-meta">
          <span><strong>{frame.name}</strong><small>{frame.width} × {frame.height} · {frame.size}</small></span>
          <button type="button" disabled={busy} onClick={onRemove}>移除</button>
        </div>
      ) : null}
    </div>
  );
}
