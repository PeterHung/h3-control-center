# H3 Local Studio web source

React／Vinext 原始碼用於建置 `outputs/h3-control-center/static/` 的本機控制台。

```sh
pnpm install
pnpm run portal:build
pnpm test
```

執行時的模型操作 API 由 `outputs/h3-control-center/server.py` 提供；這個前端不會把提示詞、圖片或影片送往遠端服務。
