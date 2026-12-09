import { defineConfig } from "vitest/config";

// Unit tests for plain TypeScript modules. Component tests (jsdom, Testing Library) are
// added when the first interactive screen is built.
export default defineConfig({
  test: {
    environment: "node",
    include: ["{app,lib}/**/*.test.{ts,tsx}"],
  },
});
