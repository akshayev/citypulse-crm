import { fileURLToPath } from "node:url";
import { defineConfig } from "vitest/config";

// Unit tests for the pure helpers. Browser tests live in e2e/ (Playwright).
export default defineConfig({
  resolve: { alias: { "@": fileURLToPath(new URL(".", import.meta.url)) } },
  test: {
    include: ["tests/**/*.test.ts"],
    // The app is used in India; dates are tested as a user there sees them.
    env: { TZ: "Asia/Kolkata" },
  },
});
