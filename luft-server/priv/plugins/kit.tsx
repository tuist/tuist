// Luft's plugin kit: the only module a plugin's screens may import, as "./luft".
// `LuftServer.Threads.Cards` writes it, and the card kit as "./card", beside the
// screens. Published plugins depend on every export and prop here: add to them,
// but never remove, rename or change one (`priv/plugins/surface.json`).
import { effect, host, mount as mountApp, resource, Scroll, signal, Text, View } from "nsh";
import { Button, createNavStack, Input, NavPage, NavStack, Switch } from "nsh/base";
import { Caption, Row } from "./card";

export { Badge, Body, Caption, Divider, HStack, Meter, Row, Spacer, Stat, Title, VStack } from "./card";
export { signal };

type Children = JSX.Element | string | number | (JSX.Element | string | number)[];
type Values = Record<string, unknown>;
export type PluginRecord = { id: string; revision: number; created_at: string; updated_at: string } & Record<string, any>;
type Field = { position: number; title: string; type: string; required?: boolean; default?: unknown; values?: string[]; collection?: string };
type Contract = {
  collections: Record<string, { title: string; fields: Record<string, Field> }>;
  actions: Record<string, { title: string; record?: string; destructive?: boolean; input: Record<string, Field> }>;
  can_act: boolean;
};
type Options = { where?: Values; search?: string; sort?: string; limit?: number; offset?: number };
type Route = { name: string; params: Values; title?: string };

const app = host.params as unknown as Contract;
// The contract keys fields by name; `position` is the order the author gave.
const ordered = (fields: Record<string, Field>) =>
  Object.entries(fields).sort(([, a], [, b]) => a.position - b.position);

const nav = createNavStack<Route>([]);
// Every list reloads after an action, because an action may change any record.
const written = signal(0);
const problem = signal<string | null>(null);

const FEATURES = [
  "ActionButton", "ActionForm", "Badge", "Body", "Caption", "Divider", "HStack", "Meter", "Page", "RecordList",
  "Row", "Section", "Spacer", "Stat", "Title", "VStack", "act", "back", "open", "record", "records", "screens",
  "signal", "supports",
];

/** Whether this version of Luft has a feature. Ask this, never which version it is. */
export function supports(feature: string): boolean {
  return FEATURES.includes(feature);
}

/** Shows the plugin. It opens on `home`; `open` pushes the others. */
export function screens(all: { home: (params: any) => JSX.Element } & Record<string, (params: any) => JSX.Element>) {
  nav.push({ name: "home", params: {} });
  mountApp(() => (
    <NavStack state={nav} class="flex-1">
      {(route) => {
        const Screen = all[route.name] ?? all.home;
        return <Screen {...route.params} />;
      }}
    </NavStack>
  ));
}

/** Opens another screen with its parameters, such as `open("ticket", { id })`. */
export function open(name: string, params: Values = {}) {
  problem.set(null);
  nav.push({ name, params });
}

/** Goes back to the screen before. */
export function back() {
  if (nav.routes().length > 1) nav.pop();
}

// The bar and its Back belong to the app, so a screen can't take away the way out.
const place = () => {
  const routes = nav.routes();
  void host.call("place", { depth: routes.length - 1, title: routes[routes.length - 1]?.title ?? "" }).catch(() => {});
};

/** One screen: its title in the app's bar, where home shows the plugin's name, and content that scrolls. */
export function Page(props: { title: string; children: Children }) {
  const route = nav.routes()[nav.routes().length - 1];
  effect(() => {
    if (route) route.title = props.title;
    place();
  });
  return (
    <NavPage title={props.title} headerVisible={false}>
      <Scroll class="flex-1 bg-background">
        <View class="gap-6 p-4">
          {problem() ? <Text class="text-sm text-destructive">{problem()}</Text> : null}
          {props.children}
        </View>
      </Scroll>
    </NavPage>
  );
}

/** A group of content under an optional heading. */
export function Section(props: { title?: string; children: Children }) {
  return (
    <View class="gap-2">
      {props.title ? <Text class="text-sm font-semibold text-muted-foreground">{props.title}</Text> : null}
      {props.children}
    </View>
  );
}

/**
 * Records of a collection, kept current after every action. Call it once per
 * component: `const tickets = records("tickets", () => ({ where: { status: "open" } }))`,
 * then `tickets.items()`, `tickets.total()`, `tickets.loading()`, `tickets.error()`.
 */
export function records(collection: string, options: () => Options = () => ({})) {
  const found = resource(
    () => ({ options: options(), written: written() }),
    async (source: { options: Options; written: number }) => {
      const answer = (await host.call("query", { collection, options: source.options })) as any;
      if (answer?.error) throw new Error(answer.error);
      return { items: (answer?.items ?? []) as PluginRecord[], total: (answer?.total ?? 0) as number };
    },
  );
  return {
    items: () => found()?.items ?? [],
    total: () => found()?.total ?? 0,
    loading: () => found.loading() && !found(),
    error: () => (found.error() ? String((found.error() as Error).message ?? found.error()) : null),
    reload: () => found.refetch(),
  };
}

/** One record by id, or null while it loads or when it is gone. */
export function record(collection: string, id: string) {
  const found = records(collection, () => ({ where: { id }, limit: 1 }));
  return () => found.items()[0] ?? null;
}

/** Runs an action. Luft asks first when it is destructive. Answers whether it ran, and shows why not. */
export async function act(name: string, input: Values = {}): Promise<{ ok: boolean; result?: any }> {
  problem.set(null);
  // No timeout: Luft may be asking the person, and answers when they do.
  const answer = (await host.call("act", { action: name, input }, { timeout: 0 }).catch(() => ({
    error: "Luft couldn't run this. Try again.",
  }))) as any;
  if (answer?.ok) {
    written.set(written() + 1);
    return { ok: true, result: answer.result };
  }
  if (answer?.error) problem.set(answer.error);
  return { ok: false };
}

/** A button that runs an action, on `record` when the action needs one. Hidden from people who can't act. */
export function ActionButton(props: {
  action: string;
  record?: PluginRecord;
  input?: Values;
  prominent?: boolean;
  then?: (result: any) => void;
  children?: string;
}) {
  const running = signal(false);
  const action = app.actions?.[props.action];
  if (!action || !app.can_act) return null;
  const press = async () => {
    if (running()) return;
    running.set(true);
    const answer = await act(props.action, { ...props.input, ...(props.record ? { id: props.record.id } : {}) });
    running.set(false);
    if (answer.ok) props.then?.(answer.result);
  };
  const [fill, label] = action.destructive
    ? ["bg-muted", "text-destructive"]
    : props.prominent
      ? ["bg-primary", "text-primary-foreground"]
      : ["bg-muted", "text-foreground"];
  return (
    <Button
      onPress={press}
      disabled={running()}
      class={`min-h-11 items-center justify-center rounded-full px-4 active:opacity-70 disabled:opacity-50 ${fill}`}
    >
      <Text class={`truncate text-base font-semibold ${label}`}>{props.children ?? action.title}</Text>
    </Button>
  );
}

/** A form for an action's input, drawn from the plugin's contract. `values` fills it in, such as from a record. */
export function ActionForm(props: {
  action: string;
  record?: PluginRecord;
  values?: Values;
  then?: (result: any) => void;
}) {
  const action = app.actions?.[props.action];
  if (!action || !app.can_act) return null;
  const start: Values = {};
  // A field the record has but leaves empty was emptied: its default would fill it again.
  const held = (props.record && action.record && app.collections[action.record]?.fields) || {};
  for (const [name, field] of ordered(action.input))
    start[name] =
      props.values?.[name] ??
      props.record?.[name] ??
      (name in held ? undefined : field.default) ??
      (field.type === "boolean" ? false : undefined);
  const values = signal<Values>(start);
  const set = (name: string, value: unknown) => values.set({ ...values(), [name]: value });
  const input = () => {
    const given: Values = {};
    for (const [name, field] of ordered(action.input)) {
      const value = values()[name];
      if (value === undefined || value === "") continue;
      given[name] = field.type === "integer" || field.type === "number" ? number(field, value) : value;
    }
    return given;
  };
  return (
    <View class="gap-4">
      {ordered(action.input).map(([name, field]) => (
        <FieldInput field={field} value={() => values()[name]} change={(value) => set(name, value)} />
      ))}
      <Submit action={props.action} record={props.record} input={input} then={props.then} />
    </View>
  );
}

// Many keyboards write 12,5. With a comma before three digits nobody can tell
// a decimal from thousands. Null would reach Luft as a field left empty.
function number(field: Field, value: unknown): number {
  const text = String(value).trim();
  const parsed = text === "" || /,\d{3}$/.test(text) ? NaN : Number(text.replace(",", "."));
  if (!Number.isFinite(parsed)) throw new Error(`${field.title}: enter a number such as 12.5.`);
  return parsed;
}

function Submit(props: { action: string; record?: PluginRecord; input: () => Values; then?: (result: any) => void }) {
  const running = signal(false);
  const press = async () => {
    if (running()) return;
    let input: Values;
    try {
      input = props.input();
    } catch (error) {
      problem.set((error as Error).message);
      return;
    }
    running.set(true);
    const answer = await act(props.action, { ...input, ...(props.record ? { id: props.record.id } : {}) });
    running.set(false);
    if (answer.ok) props.then?.(answer.result);
  };
  return (
    <Button
      onPress={press}
      disabled={running()}
      class="min-h-11 items-center justify-center rounded-full bg-primary px-4 active:opacity-70 disabled:opacity-50"
    >
      <Text class="text-base font-semibold text-primary-foreground">{app.actions[props.action].title}</Text>
    </Button>
  );
}

function FieldInput(props: { field: Field; value: () => unknown; change: (value: unknown) => void }) {
  const { field } = props;
  if (field.type === "boolean")
    return (
      <View class="min-h-11 flex-row items-center justify-between">
        <Text class="text-base text-foreground">{field.title}</Text>
        <Switch
          checked={props.value() === true}
          accessibilityLabel={field.title}
          onChange={(event) => props.change(event.checked)}
          trackClass="h-8 w-14 justify-center rounded-full bg-muted p-1 checked:bg-primary"
          thumbClass="h-6 w-6 rounded-full bg-white checked:translate-x-6"
        />
      </View>
    );
  if (field.type === "enum")
    return <Choices title={field.title} options={(field.values ?? []).map((v) => [v, v])} {...pick(props)} />;
  if (field.type === "reference" && field.collection)
    return <ReferenceInput field={field} {...pick(props)} />;
  const keyboard = field.type === "integer" ? "number-pad" : field.type === "number" ? "decimal-pad" : "default";
  return (
    <View class="gap-1">
      <Text class="text-sm text-muted-foreground">{field.title}</Text>
      <Input
        value={String(props.value() ?? "")}
        placeholder={field.type === "date" ? "2026-01-31" : undefined}
        multiline={field.type === "text"}
        keyboardType={keyboard as any}
        accessibilityLabel={field.title}
        onChange={(event) => props.change(event.value)}
        class={`rounded-xl bg-muted px-4 py-3 text-base text-foreground ${field.type === "text" ? "min-h-24" : "min-h-11"}`}
      />
    </View>
  );
}

const pick = (props: { value: () => unknown; change: (value: unknown) => void }) => ({
  value: props.value,
  change: props.change,
});

function ReferenceInput(props: { field: Field; value: () => unknown; change: (value: unknown) => void }) {
  const target = props.field.collection as string;
  const found = records(target, () => ({ limit: 50 }));
  return (
    <Choices
      title={props.field.title}
      options={found.items().map((item) => [item.id, label(target, item)])}
      value={props.value}
      change={props.change}
    />
  );
}

function Choices(props: { title: string; options: string[][]; value: () => unknown; change: (value: unknown) => void }) {
  return (
    <View class="gap-1">
      <Text class="text-sm text-muted-foreground">{props.title}</Text>
      <View class="flex-row flex-wrap gap-2">
        {props.options.map(([id, text]) => (
          <Button
            selected={props.value() === id}
            onPress={() => props.change(props.value() === id ? undefined : id)}
            class={`min-h-11 justify-center rounded-full px-4 active:opacity-70 ${props.value() === id ? "bg-primary" : "bg-muted"}`}
          >
            <Text class={`text-base ${props.value() === id ? "text-primary-foreground" : "text-foreground"}`}>{text}</Text>
          </Button>
        ))}
      </View>
    </View>
  );
}

// A record's first text field, which people recognize it by.
function label(collection: string, item: PluginRecord): string {
  const fields = ordered(app.collections?.[collection]?.fields ?? {});
  const named = fields.find(([name]) => ["name", "title"].includes(name)) ?? fields.find(([, f]) => f.type === "string");
  return String((named && item[named[0]]) ?? "Untitled");
}

/** A list of records that says when it is loading, empty or failing. `press` makes rows open something. */
export function RecordList(props: {
  collection: string;
  options?: () => Options;
  row?: (item: PluginRecord) => { title: string; detail?: string; trailing?: string };
  press?: (item: PluginRecord) => void;
  empty?: string;
}) {
  const found = records(props.collection, props.options);
  const row = props.row ?? ((item: PluginRecord) => ({ title: label(props.collection, item) }));
  return (
    <View>
      {found.error() ? <Text class="text-sm text-destructive">{found.error()}</Text> : null}
      {found.loading() ? <Caption>Loading…</Caption> : null}
      {!found.loading() && !found.error() && found.items().length === 0 ? (
        <Caption>{props.empty ?? "Nothing here yet."}</Caption>
      ) : null}
      {found.items().map((item) =>
        props.press ? (
          <Button onPress={() => props.press?.(item)} class="active:opacity-70">
            <Row {...row(item)} />
          </Button>
        ) : (
          <Row {...row(item)} />
        ),
      )}
      {found.total() > found.items().length ? (
        <Caption>{`Showing ${found.items().length} of ${found.total()}`}</Caption>
      ) : null}
    </View>
  );
}

// The app sends this when someone else may have changed the records, and when
// the person presses Back in its bar, which it counts in `backs`.
let backs = 0;
host.on("changed", (state: any) => {
  if (typeof state?.backs === "number" && state.backs !== backs) {
    backs = state.backs;
    back();
  } else written.set(written() + 1);
});
