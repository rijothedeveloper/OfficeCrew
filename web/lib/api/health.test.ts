import { afterEach, describe, expect, it, vi } from "vitest";

import { createApiClient } from "./client";
import { getApiStatus } from "./health";

afterEach(() => {
  vi.unstubAllEnvs();
});

describe("getApiStatus", () => {
  it("calls /healthz on the configured API and reports ok", async () => {
    vi.stubEnv("API_URL", "http://api.test:9000");
    const requested: string[] = [];
    const fetchStub: typeof fetch = async (input) => {
      requested.push(input instanceof Request ? input.url : String(input));
      return Response.json({ status: "ok" });
    };

    expect(await getApiStatus(createApiClient(fetchStub))).toBe("ok");
    expect(requested).toEqual(["http://api.test:9000/healthz"]);
  });

  it("reports unreachable when the API answers with an error", async () => {
    const fetchStub: typeof fetch = async () =>
      Response.json({ detail: "boom" }, { status: 500 });

    expect(await getApiStatus(createApiClient(fetchStub))).toBe("unreachable");
  });

  it("reports unreachable when the connection fails", async () => {
    const fetchStub: typeof fetch = async () => {
      throw new TypeError("fetch failed");
    };

    expect(await getApiStatus(createApiClient(fetchStub))).toBe("unreachable");
  });
});
