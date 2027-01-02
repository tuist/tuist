import type {
  Component,
  ComponentStatus,
  Incident,
  IncidentSeverity,
  IncidentStatus,
  IncidentUpdate,
  OverallStatus,
  StatusSnapshot,
} from "./types.js";

// The Grafana Incident API is a Twirp-style JSON-over-HTTP RPC surface. Every
// method is POST <base>/api/v1/<Service>.<Method> with a JSON body and these
// headers:
//
//   Authorization: Bearer <glsa_...>
//   Content-Type: application/json; charset=utf-8
//
// The base URL must be the per-stack proxy form
// (https://<stack>.grafana.net/api/plugins/grafana-irm-app/resources) — the
// regional `incident-prod-*.grafana.net` host rejects stack-scoped service
// account tokens with "legacy auth cannot be upgraded".
//
// Reference: https://grafana.com/docs/grafana-cloud/alerting-and-irm/incident/api/

interface RawIncident {
  incidentID: string;
  title: string;
  severity?: string;
  status?: string;
  isDrill?: boolean;
  incidentType?: string;
  createdTime?: string;
  modifiedTime?: string;
  closedTime?: string | null;
  summary?: string;
  incidentStart?: string;
  incidentEnd?: string | null;
  severityLabel?: string;
  labels?: RawLabel[];
}

interface RawLabel {
  // Grafana Incident returns labels as `{ key, label }` where `label` holds
  // the value (named that way because the field is a "label field"). Older
  // and nested shapes are tolerated for safety.
  key?: string;
  label?: string | { key?: string; value?: string };
  value?: string;
}

interface RawFieldSelectOption {
  uuid?: string;
  value?: string;
  label?: string;
  description?: string;
  color?: string;
  icon?: string;
}

interface RawField {
  uuid?: string;
  name?: string;
  slug?: string;
  domainName?: string;
  archived?: boolean;
  selectoptions?: RawFieldSelectOption[];
}

interface QueryIncidentsResponse {
  error?: string;
  incidents?: RawIncident[];
  cursor?: { hasMore: boolean; nextValue: string };
}

interface RawKeyUpdate {
  id?: string;
  title?: string;
  content?: string;
  createdTime?: string;
  modifiedTime?: string;
  statusID?: string;
  scope?: string;
}

interface QueryKeyUpdatesResponse {
  error?: string;
  keyUpdates?: RawKeyUpdate[];
  cursor?: { hasMore: boolean; nextValue: string };
}

interface QueryOrgStatusesResponse {
  error?: string;
  configurations?: {
    statuses?: {
      statusID: string;
      slug?: string;
      name?: string;
      category?: string;
    }[];
  }[];
}

interface GetFieldsResponse {
  error?: string;
  fields?: RawField[];
}

const SEVERITY_MAP: Record<string, IncidentSeverity> = {
  pending: "minor",
  minor: "minor",
  major: "major",
  critical: "critical",
};

function severityFrom(input: string | undefined, labels: RawLabel[] = []): IncidentSeverity {
  if (labels.some((l) => labelValue(l)?.toLowerCase() === "maintenance")) return "maintenance";
  if (!input) return "minor";
  return SEVERITY_MAP[input.toLowerCase()] ?? "minor";
}

function statusFrom(input: string | undefined): IncidentStatus {
  if (!input) return "investigating";
  switch (input.trim().toLowerCase()) {
    case "identified":
      return "identified";
    case "monitoring":
      return "monitoring";
    case "resolved":
      return "resolved";
    default:
      return "investigating";
  }
}

function labelKey(l: RawLabel): string | undefined {
  if (l.key) return l.key;
  if (typeof l.label === "object" && l.label !== null) return l.label.key;
  return undefined;
}

function labelValue(l: RawLabel): string | undefined {
  if (typeof l.label === "string") return l.label;
  if (typeof l.label === "object" && l.label !== null) return l.label.value;
  return l.value;
}

function affectedComponentsFrom(
  labels: RawLabel[] | undefined,
  componentLabelKey: string,
  knownIds: Set<string>,
): string[] {
  if (!labels) return [];
  const wanted = componentLabelKey.toLowerCase();
  const ids = new Set<string>();
  for (const l of labels) {
    const key = labelKey(l)?.toLowerCase();
    const value = labelValue(l);
    if (key === wanted && value && knownIds.has(value)) ids.add(value);
  }
  return Array.from(ids);
}

const WITHHELD_LABELS = new Set(["security", "confidential"]);

// IRM also holds incidents opened for internal coordination, so an incident is
// public only when someone labelled it with a component shown on the page.
function isPublic(raw: RawIncident, componentLabelKey: string, knownIds: Set<string>): boolean {
  if (raw.incidentType === "private") return false;
  const withheld = raw.labels?.some((l) =>
    [labelKey(l), labelValue(l)].some((text) => text && WITHHELD_LABELS.has(text.trim().toLowerCase())),
  );
  return !withheld && affectedComponentsFrom(raw.labels, componentLabelKey, knownIds).length > 0;
}

function summaryUpdate(raw: RawIncident): IncidentUpdate[] {
  const updates: IncidentUpdate[] = [];
  if (raw.summary) {
    updates.push({
      at: raw.modifiedTime ?? raw.createdTime ?? new Date().toISOString(),
      status: statusFrom(raw.status),
      body: raw.summary,
    });
  }
  return updates;
}

function toIncident(
  raw: RawIncident,
  componentLabelKey: string,
  knownIds: Set<string>,
  updates = summaryUpdate(raw),
): Incident {
  return {
    id: raw.incidentID,
    title: raw.title,
    severity: severityFrom(raw.severity, raw.labels),
    status: statusFrom(raw.status),
    affectedComponents: affectedComponentsFrom(raw.labels, componentLabelKey, knownIds),
    startedAt: raw.incidentStart ?? raw.createdTime ?? new Date().toISOString(),
    resolvedAt: raw.closedTime ?? raw.incidentEnd ?? null,
    updates,
  };
}

const SEVERITY_RANK: Record<IncidentSeverity, number> = {
  maintenance: 0,
  minor: 1,
  major: 2,
  critical: 3,
};

function severityToComponentStatus(s: IncidentSeverity): ComponentStatus {
  switch (s) {
    case "maintenance":
      return "under_maintenance";
    case "minor":
      return "degraded_performance";
    case "major":
      return "partial_outage";
    case "critical":
      return "major_outage";
  }
}

function rollUpComponents(defs: Omit<Component, "status">[], active: Incident[]): Component[] {
  const worst = new Map<string, IncidentSeverity>();
  for (const i of active) {
    for (const id of i.affectedComponents) {
      const cur = worst.get(id);
      if (!cur || SEVERITY_RANK[i.severity] > SEVERITY_RANK[cur]) worst.set(id, i.severity);
    }
  }
  return defs.map((c) => ({
    ...c,
    status: worst.has(c.id) ? severityToComponentStatus(worst.get(c.id)!) : "operational",
  }));
}

function rollUpOverall(components: Component[]): OverallStatus {
  const order: ComponentStatus[] = [
    "major_outage",
    "partial_outage",
    "degraded_performance",
    "under_maintenance",
    "operational",
  ];
  for (const status of order) {
    if (components.some((c) => c.status === status)) return status;
  }
  return "operational";
}

interface ClientOpts {
  baseUrl: string;
  token: string;
}

const KEY_UPDATE_CONCURRENCY = 5;

async function rpc<T>(opts: ClientOpts, method: string, body: object): Promise<T> {
  const url = `${opts.baseUrl.replace(/\/$/, "")}/api/v1/${method}`;
  const response = await fetch(url, {
    method: "POST",
    headers: {
      Authorization: `Bearer ${opts.token}`,
      "Content-Type": "application/json; charset=utf-8",
    },
    body: JSON.stringify(body),
  });
  const text = await response.text();
  if (!response.ok) {
    throw new Error(`Grafana Incident ${method} returned ${response.status}: ${text.slice(0, 500)}`);
  }
  let json: { error?: string } & T;
  try {
    json = JSON.parse(text) as { error?: string } & T;
  } catch {
    throw new Error(`Grafana Incident ${method} returned non-JSON: ${text.slice(0, 500)}`);
  }
  if (json.error) {
    throw new Error(`Grafana Incident ${method} returned error: ${json.error}`);
  }
  return json;
}

async function queryIncidents(opts: ClientOpts, queryString: string, limit = 100): Promise<RawIncident[]> {
  const out: RawIncident[] = [];
  let cursor: string | undefined;
  for (let page = 0; page < 5; page++) {
    const body: Record<string, unknown> = { query: { queryString, limit, orderDirection: "DESC" } };
    if (cursor) body.cursor = cursor;
    const res = await rpc<QueryIncidentsResponse>(opts, "IncidentsService.QueryIncidents", body);
    const batch = res.incidents ?? [];
    out.push(...batch);
    if (!res.cursor?.hasMore) break;
    cursor = res.cursor.nextValue;
  }
  return out;
}

async function queryKeyUpdates(opts: ClientOpts, incidentID: string, limit = 100): Promise<RawKeyUpdate[]> {
  const out: RawKeyUpdate[] = [];
  let cursor: string | undefined;
  for (let page = 0; page < 5; page++) {
    const body: Record<string, unknown> = {
      query: {
        incidentID,
        limit,
        orderDirection: "DESC",
        orderField: "createdTime",
        contentType: "text/plain",
      },
    };
    if (cursor) body.cursor = cursor;
    const res = await rpc<QueryKeyUpdatesResponse>(opts, "KeyUpdatesService.QueryKeyUpdates", body);
    out.push(...(res.keyUpdates ?? []));
    if (!res.cursor?.hasMore) break;
    cursor = res.cursor.nextValue;
  }
  return out;
}

function incidentUpdates(
  raw: RawIncident,
  keyUpdates: RawKeyUpdate[],
  statuses: Map<string, IncidentStatus>,
): IncidentUpdate[] {
  const updates = keyUpdates
    .filter((update) => update.scope !== "private" && update.content?.trim())
    .map((update) => ({
      at: update.createdTime ?? update.modifiedTime ?? raw.modifiedTime ?? raw.createdTime ?? new Date().toISOString(),
      status: statuses.get(update.statusID ?? "") ?? statusFrom(update.title),
      title: update.title?.trim() || undefined,
      body: update.content!.trim(),
    }));
  return updates.length > 0 ? updates : summaryUpdate(raw);
}

async function hydrateIncidents(
  opts: ClientOpts,
  rawIncidents: RawIncident[],
  componentLabelKey: string,
  knownIds: Set<string>,
): Promise<Incident[]> {
  if (rawIncidents.length === 0) return [];
  const res = await rpc<QueryOrgStatusesResponse>(opts, "StatusService.QueryOrgStatuses", {});
  const statuses = new Map<string, IncidentStatus>();
  for (const config of res.configurations ?? []) {
    for (const status of config.statuses ?? []) {
      statuses.set(
        status.statusID,
        statusFrom(status.category === "resolved" ? "resolved" : status.slug || status.name || status.category),
      );
    }
  }
  const incidents = new Array<Incident>(rawIncidents.length);
  let nextIndex = 0;

  async function hydrateNext(): Promise<void> {
    while (nextIndex < rawIncidents.length) {
      const index = nextIndex++;
      const raw = rawIncidents[index]!;
      const keyUpdates = await queryKeyUpdates(opts, raw.incidentID);
      incidents[index] = toIncident(raw, componentLabelKey, knownIds, incidentUpdates(raw, keyUpdates, statuses));
    }
  }

  await Promise.all(Array.from({ length: Math.min(KEY_UPDATE_CONCURRENCY, rawIncidents.length) }, () => hydrateNext()));
  return incidents;
}

function withinLastDays(iso: string | null | undefined, days: number): boolean {
  if (!iso) return false;
  const t = Date.parse(iso);
  if (Number.isNaN(t)) return false;
  return Date.now() - t <= days * 24 * 60 * 60_000;
}

async function fetchComponentDefinitions(opts: ClientOpts, labelKey: string): Promise<Omit<Component, "status">[]> {
  const res = await rpc<GetFieldsResponse>(opts, "FieldsService.GetFields", {
    domainName: "labels",
  });
  const fields = res.fields ?? [];
  const wanted = labelKey.toLowerCase();
  const field = fields.find(
    (f) => !f.archived && (f.name?.toLowerCase() === wanted || f.slug?.toLowerCase() === wanted),
  );
  if (!field) return [];
  return (field.selectoptions ?? [])
    .filter((opt) => typeof opt.value === "string" && opt.value.length > 0)
    .map((opt) => ({
      id: opt.value!,
      name: opt.label?.trim() || opt.value!,
      description: opt.description?.trim() ?? "",
    }));
}

export interface RawSnapshot {
  componentField: RawField | null;
  active: RawIncident[];
  recent: RawIncident[];
}

export async function fetchRawFields(env: {
  GRAFANA_INCIDENT_API_URL: string;
  GRAFANA_INCIDENT_API_TOKEN?: string;
}): Promise<RawField[]> {
  if (!env.GRAFANA_INCIDENT_API_TOKEN) {
    throw new Error("GRAFANA_INCIDENT_API_TOKEN is not set");
  }
  const opts: ClientOpts = {
    baseUrl: env.GRAFANA_INCIDENT_API_URL,
    token: env.GRAFANA_INCIDENT_API_TOKEN,
  };
  const res = await rpc<GetFieldsResponse>(opts, "FieldsService.GetFields", {
    domainName: "labels",
  });
  return res.fields ?? [];
}

export async function fetchRawIncidents(env: {
  GRAFANA_INCIDENT_API_URL: string;
  GRAFANA_INCIDENT_API_TOKEN?: string;
  GRAFANA_COMPONENT_LABEL_KEY: string;
}): Promise<RawSnapshot> {
  if (!env.GRAFANA_INCIDENT_API_TOKEN) {
    throw new Error("GRAFANA_INCIDENT_API_TOKEN is not set");
  }
  const opts: ClientOpts = {
    baseUrl: env.GRAFANA_INCIDENT_API_URL,
    token: env.GRAFANA_INCIDENT_API_TOKEN,
  };
  const wanted = env.GRAFANA_COMPONENT_LABEL_KEY.toLowerCase();
  const [fieldsRes, active, recentAll] = await Promise.all([
    rpc<GetFieldsResponse>(opts, "FieldsService.GetFields", { domainName: "labels" }),
    queryIncidents(opts, "isdrill:false status:active"),
    queryIncidents(opts, "isdrill:false status:resolved"),
  ]);
  const componentField =
    (fieldsRes.fields ?? []).find(
      (f) => !f.archived && (f.name?.toLowerCase() === wanted || f.slug?.toLowerCase() === wanted),
    ) ?? null;
  const recent = recentAll.filter((i) => withinLastDays(i.closedTime ?? i.incidentEnd ?? i.modifiedTime, 14));
  return { componentField, active, recent };
}

export async function fetchStatusFromGrafana(env: {
  GRAFANA_INCIDENT_API_URL: string;
  GRAFANA_INCIDENT_API_TOKEN?: string;
  GRAFANA_COMPONENT_LABEL_KEY: string;
}): Promise<StatusSnapshot> {
  if (!env.GRAFANA_INCIDENT_API_TOKEN) {
    throw new Error("GRAFANA_INCIDENT_API_TOKEN is not set");
  }
  const opts: ClientOpts = {
    baseUrl: env.GRAFANA_INCIDENT_API_URL,
    token: env.GRAFANA_INCIDENT_API_TOKEN,
  };
  const [defs, activeAll, recentAll] = await Promise.all([
    fetchComponentDefinitions(opts, env.GRAFANA_COMPONENT_LABEL_KEY),
    queryIncidents(opts, "isdrill:false status:active"),
    queryIncidents(opts, "isdrill:false status:resolved"),
  ]);
  const knownIds = new Set(defs.map((d) => d.id));
  const active = activeAll.filter((i) => isPublic(i, env.GRAFANA_COMPONENT_LABEL_KEY, knownIds));
  const recent = recentAll.filter(
    (i) =>
      isPublic(i, env.GRAFANA_COMPONENT_LABEL_KEY, knownIds) &&
      withinLastDays(i.closedTime ?? i.incidentEnd ?? i.modifiedTime, 14),
  );
  const incidents = await hydrateIncidents(opts, [...active, ...recent], env.GRAFANA_COMPONENT_LABEL_KEY, knownIds);
  const activeIncidents = incidents.slice(0, active.length);
  const recentIncidents = incidents.slice(active.length);
  const components = rollUpComponents(defs, activeIncidents);
  return {
    overall: rollUpOverall(components),
    components,
    activeIncidents,
    recentIncidents,
    fetchedAt: new Date().toISOString(),
  };
}
