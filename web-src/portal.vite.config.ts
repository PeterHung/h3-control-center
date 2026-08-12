import react from "@vitejs/plugin-react";
import { defineConfig } from "vite";

export default defineConfig({
  root: "portal-src",
  plugins: [react()],
  build: {
    outDir: "../portal-dist",
    emptyOutDir: true,
  },
});
