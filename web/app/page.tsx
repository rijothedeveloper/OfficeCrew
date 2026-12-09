import { connection } from "next/server";

import { getApiStatus } from "@/lib/api/health";

export default async function Home() {
  // Wait for a real request: without this the page is rendered once at build time and
  // would show whatever the API answered then.
  await connection();
  const status = await getApiStatus();

  return (
    <main>
      <h1>OfficeCrew</h1>
      <p>{status === "ok" ? "API connected." : "API not reachable."}</p>
    </main>
  );
}
