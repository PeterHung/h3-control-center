# H3 Local Studio for macOS

一套針對 Apple Silicon 的本機 MiniMax H3 部署與網頁控制工具。專案提供一鍵部署、一鍵清除，以及只監聽 `127.0.0.1` 的瀏覽器控制台。

本倉庫不包含 MiniMax H3 模型權重、生成影片、使用者上傳圖片或 `h3.c` 原始碼；部署腳本會從官方來源取得需要的內容。

## 功能

- 安裝並檢查 Hugging Face CLI、FFmpeg 與 FFprobe。
- 下載 FL2VA 權重並支援中斷續傳。
- 下載、編譯及檢查 [antirez/h3.c](https://github.com/antirez/h3.c)。
- 以文字生成影片，或用 PNG／JPEG 首幀與選填尾幀生成動畫。
- 使用 SSD streaming 降低統一記憶體壓力。
- 顯示執行紀錄、停止工作、播放輸出及安全清除本機資料。
- 啟動時實測 Metal，避免在無 GPU 權限的隔離程序中誤啟動生成。

## 需求

- macOS 與 Apple Silicon。
- Xcode Command Line Tools。
- 首次下載 FL2VA 前至少保留約 170 GiB 可用空間。
- 使用前自行閱讀並確認 MiniMax H3 模型授權適用於所在地與用途。

## 開始使用

依序在 Finder 雙擊：

1. `outputs/H3-一鍵部署.command`
2. `outputs/H3-開啟控制台.command`

需要移除模型與相關本機資料時，雙擊：

```text
outputs/H3-一鍵清除.command
```

清除前會顯示計畫並要求輸入 `DELETE H3`。預設保留 `h3.c` 原始碼、Homebrew 共用工具、Hugging Face 登入憑證及其他模型。

## 一鍵發布至 GitHub

擁有倉庫寫入權限的維護者可雙擊 `H3-一鍵推送GitHub.command`。腳本會安裝 GitHub CLI、使用瀏覽器登入、檢查遠端歷史，再推送 `main`；不會強制覆蓋已分岔或較新的遠端內容。

## 影片時長

H3 以 24 FPS 生成，合法幀數會向上對齊為 `5 + 17 × n`。引擎最高支援 362 幀，約 15.08 秒。目前網頁的快速預覽與平衡品質模式均使用 22 幀，約 0.92 秒，以控制 M1／32 GB 環境的等待時間與 SSD 讀取量。

## 專案結構

```text
outputs/                 可直接使用的 macOS 腳本與本機控制服務
outputs/h3-control-center/static/
                         已建置的瀏覽器介面
web-src/                 React／Vinext 控制台原始碼與測試
work/                    執行後才建立，已由 .gitignore 排除
```

## 重建網頁

控制台原始碼使用 pnpm：

```sh
cd web-src
pnpm install
pnpm run portal:build
pnpm test
rsync -a --delete portal-dist/ ../outputs/h3-control-center/static/
```

## 安全設計

- 控制服務只綁定 `127.0.0.1`。
- 變更狀態的請求需要本機控制標頭。
- 圖片限制為可解碼的 PNG／JPEG、20 MB、最長邊 8192 像素及總計 4,000 萬像素。
- 上傳檔案改用隨機名稱並限制在專用暫存目錄。
- 永久清除需要明確確認，並拒絕危險或不符合身分的路徑。

## 上游與授權

推論引擎來自 [antirez/h3.c](https://github.com/antirez/h3.c)，模型來自 `MiniMaxAI/MiniMax-H3`。兩者各自適用其上游授權；本倉庫不重新散布其原始碼或權重。
