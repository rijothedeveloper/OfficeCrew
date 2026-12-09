import { type ApiClient, createApiClient } from "./client";

export type ApiStatus = "ok" | "unreachable";

/** Ask the API's health check. Any failure, from a refused connection to a 500, is "unreachable". */
export async function getApiStatus(client: ApiClient = createApiClient()): Promise<ApiStatus> {
  try {
    const { data } = await client.GET("/healthz");
    return data?.status === "ok" ? "ok" : "unreachable";
  } catch {
    return "unreachable";
  }
}
