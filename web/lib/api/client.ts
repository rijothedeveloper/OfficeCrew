import createClient from "openapi-fetch";

import type { paths } from "./schema";

/**
 * Typed client for the FastAPI service. Paths, parameters and response types all come
 * from `schema.d.ts`, which `make client` generates from the API's OpenAPI schema;
 * no API type is written by hand (CLAUDE.md conventions).
 */
export function createApiClient(fetchImpl?: typeof fetch) {
  return createClient<paths>({
    // Read on the server at request time; `make dev` sets it. The browser never sees it.
    baseUrl: process.env.API_URL ?? "http://127.0.0.1:8000",
    fetch: fetchImpl,
  });
}

export type ApiClient = ReturnType<typeof createApiClient>;
