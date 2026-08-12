import type { Metadata } from "next";
import "./globals.css";

export const metadata: Metadata = {
  title: "H3 Local Studio",
  description: "MiniMax H3 的本機部署、文字影片與圖片動畫控制台。",
};

export default function RootLayout({
  children,
}: Readonly<{ children: React.ReactNode }>) {
  return (
    <html lang="zh-Hant">
      <body>{children}</body>
    </html>
  );
}
