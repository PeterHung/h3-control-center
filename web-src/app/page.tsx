import type { Metadata } from "next";
import { ControlPanel } from "../portal-src/ControlPanel";

export const metadata: Metadata = {
  title: "H3 Local Studio",
  description: "在 Apple Silicon 上部署 MiniMax H3，從文字或圖片生成本機影片。",
};

export default function Home() {
  return <ControlPanel />;
}
