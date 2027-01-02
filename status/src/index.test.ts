import { afterEach, describe, expect, it, vi } from "vitest";
import app from "./index.js";

const ENV = {
  USE_FAKE_DATA: "false",
  STATUS_PAGE_TITLE: "Tuist Status",
  GRAFANA_INCIDENT_API_URL: "https://tuist.grafana.net/api/plugins/grafana-irm-app/resources",
  GRAFANA_INCIDENT_API_TOKEN: "test-token",
  GRAFANA_COMPONENT_LABEL_KEY: "affected_service",
};

const CACHE_LABEL = { key: "affected_service", label: "Cache" };

const PUBLIC_INCIDENT = { incidentID: "public", title: "Cache outage", labels: [CACHE_LABEL] };

const WITHHELD_INCIDENTS = [
  { incidentID: "unlabelled", title: "Suspected credential leak", labels: [] },
  {
    incidentID: "unknown-component",
    title: "Intrusion on a build host",
    labels: [{ key: "affected_service", label: "Vault" }],
  },
  { incidentID: "other-label", title: "Stolen laptop", labels: [{ key: "team", label: "Cache" }] },
  { incidentID: "private", title: "Embargoed vulnerability", incidentType: "private", labels: [CACHE_LABEL] },
  {
    incidentID: "security-value",
    title: "Attacker in the cache",
    labels: [CACHE_LABEL, { key: "type", label: "Security" }],
  },
  {
    incidentID: "confidential-key",
    title: "Customer data exposure",
    labels: [CACHE_LABEL, { key: "confidential", label: "true" }],
  },
];

function installGrafana(state: "active" | "resolved"): { hydrated: string[] } {
  const hydrated: string[] = [];
  const now = new Date().toISOString();
  const incidents = [PUBLIC_INCIDENT, ...WITHHELD_INCIDENTS].map((incident) => ({
    ...incident,
    severity: "critical",
    status: state,
    isDrill: false,
    createdTime: now,
    closedTime: state === "resolved" ? now : undefined,
    summary: `summary of ${incident.incidentID}`,
  }));
  vi.stubGlobal(
    "fetch",
    vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const method = input.toString().split("/api/v1/")[1];
      const body = JSON.parse(String(init?.body));
      switch (method) {
        case "FieldsService.GetFields":
          return Response.json({ fields: [{ name: "affected_service", selectoptions: [{ value: "Cache" }] }] });
        case "StatusService.QueryOrgStatuses":
          return Response.json({ configurations: [] });
        case "IncidentsService.QueryIncidents":
          return Response.json({ incidents: body.query.queryString.includes(`status:${state}`) ? incidents : [] });
        case "KeyUpdatesService.QueryKeyUpdates":
          hydrated.push(body.query.incidentID);
          return Response.json({
            keyUpdates: [
              { content: `update on ${body.query.incidentID}`, scope: "internal", createdTime: now },
              { content: `private note on ${body.query.incidentID}`, scope: "private", createdTime: now },
            ],
          });
        default:
          throw new Error(`unmocked method: ${method}`);
      }
    }),
  );
  return { hydrated };
}

afterEach(() => {
  vi.unstubAllGlobals();
});

describe.each(["active", "resolved"] as const)("public routes with %s incidents", (state) => {
  it.each(["/", "/api/status.json", "/feed.rss", "/feed.atom"])("%s shows only published incidents", async (path) => {
    const { hydrated } = installGrafana(state);

    const response = await app.request(path, {}, ENV);
    const body = await response.text();

    expect(response.status).toBe(200);
    expect(body).toContain("Cache outage");
    expect(body).toContain("update on public");
    const leaked = [
      ...WITHHELD_INCIDENTS.flatMap(({ incidentID, title }) => [title, `update on ${incidentID}`]),
      "private note on public",
    ].filter((text) => body.includes(text));
    expect(leaked).toEqual([]);
    expect(hydrated).toEqual(["public"]);
  });
});
