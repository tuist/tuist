import { mkdir, readFile, rename, writeFile } from 'node:fs/promises';
import { homedir } from 'node:os';
import { isAbsolute, join } from 'node:path';
import { z } from 'zod';
import { Sandboxes, platformOf, type Options, type Sandbox, type Selection, type Store, type UI } from './sandboxes.js';
import { simulatorLink, simulatorTools, type Parameter } from './simulator.js';
import * as tools from './tools.js';
import type { Call, Result } from './tools.js';

export { Sandboxes, type Options, type Selection } from './sandboxes.js';
export { tuistLogin, tuistToken, TuistAuthenticationError } from './auth.js';

const ID = 'tuist-sandbox';
const SYSTEM = 'The coding tools (read, write, edit, patch, glob, grep and the shell) run in a Tuist sandbox, a remote Linux or macOS machine. The local checkout is not mounted there: work in the sandbox\'s working directory, and clone the repository there if it is missing. Paths are paths in the sandbox.';

// The tool that reports or switches the session's sandbox, for the model and for v1's /tuist-sandbox command.
const SWITCH = {
  name: 'tuist_sandbox',
  description: 'Show the Tuist sandbox the coding tools run in, or switch to another: target \"macos\" or \"linux\" creates a new sandbox, and a sandbox ID attaches to an existing one. Only switch when the user asks.',
  parameters: { target: { type: 'string', optional: true, description: 'macos, linux, or a sandbox ID. Leave it out to show the current sandbox.' } } as Record<string, Parameter>,
};

/** Shared by both plugin APIs: the session's sandbox for each call, and the operations on it. */
function core(store: Store, options: Options, root: (sessionID: string) => Promise<string>, host: Partial<UI> = {}) {
  // The call that waits on sign-in also shows the code in its title, whatever else the host can show.
  const calls = new Map<string, Call>();
  const ui: UI = {
    async signIn(sessionID, prompt, cancel) {
      calls.get(sessionID)?.progress(prompt.userCode ? `Tuist sign-in code ${prompt.userCode}: ${prompt.instruction}` : prompt.instruction);
      console.error(`[tuist-sandbox] Sign in to Tuist at ${prompt.url}`);
      return (await host.signIn?.(sessionID, prompt, cancel).catch(() => undefined)) ?? (() => {});
    },
    ...(host.choose ? { choose: host.choose } : {}),
  };
  const sandboxes = new Sandboxes(store, options, root, ui);
  const run = async <A>(operation: (sandbox: Sandbox, args: A, call: Call) => Promise<Result>, args: A, call: Call) => {
    calls.set(call.sessionID, call);
    try {
      return await sandboxes.use(call.sessionID, sandbox => operation(sandbox, args, call));
    } finally {
      if (calls.get(call.sessionID) === call) calls.delete(call.sessionID);
    }
  };
  const describe = (selection: Selection | undefined) => selection
    ? `Tuist ${selection.platform === 'darwin' ? 'macOS' : 'Linux'} sandbox ${selection.sandboxId}, working directory ${selection.cwd}.`
    : `No Tuist sandbox yet. The first tool call creates a ${sandboxes.platform === 'darwin' ? 'macOS' : 'Linux'} one.`;
  /**
   * Switches to `target`: macos or linux creates a sandbox, anything else attaches to that ID. Without one,
   * `interactive` asks the user to pick where the host can; otherwise it lists the account's sandboxes.
   */
  const select = async (sessionID: string, target: string | undefined, interactive = false): Promise<Result> => {
    const current = await sandboxes.selection(sessionID);
    let value = target?.trim();
    if (!value) {
      const recent = (await sandboxes.recent(sessionID)).filter(({ id }) => id !== current?.sandboxId).slice(0, 15);
      if (interactive && ui.choose) {
        value = await ui.choose(sessionID, 'Tuist sandbox for this session', [
          ...(current ? [{ value: current.sandboxId, label: `Keep ${current.sandboxId}`, description: describe(current) }] : []),
          { value: 'macos', label: 'Create a macOS sandbox' },
          { value: 'linux', label: 'Create a Linux sandbox' },
          ...recent.map(({ id, label }) => ({ value: id, label: `Attach to ${id}`, description: label })),
        ], { custom: 'Or enter a sandbox ID' });
        if (!value) return { title: 'Tuist sandbox', output: describe(current) };
      } else {
        const list = recent.map(({ id, label }) => `- ${id}: ${label}`).join('\n');
        return {
          title: 'Tuist sandbox',
          output: `${describe(current)}${list ? `\n\nOther sandboxes of the account:\n${list}` : ''}\n\nTarget macos or linux creates a new sandbox; a sandbox ID attaches to that one.`,
        };
      }
    }
    if (value === current?.sandboxId) return { title: `Tuist sandbox ${value}`, output: `Still using ${describe(current)}` };
    const platform = platformOf(/^(macos|darwin|linux)$/.test(value) ? value : undefined);
    const sandbox = await sandboxes.switch(sessionID, platform ? { platform } : { sandboxId: value });
    return { title: `Tuist sandbox ${sandbox.id}`, output: `Switched to ${describe({ sandboxId: sandbox.id, cwd: sandbox.cwd, platform: sandbox.platform, owned: !!platform })}` };
  };
  const simulator = simulatorTools({ view: options.simulatorView !== false });
  return { sandboxes, run, select, simulator };
}

// ---------------------------------------------------------------------------------------------
// OpenCode 2: `Plugin.define({ id, setup })`.

type V2Content = { type: 'text'; text: string } | { type: 'file'; uri: string; mime: string };
type V2Tool = {
  name: string;
  description: string;
  input: unknown;
  options?: Record<string, unknown>;
  execute: (input: any, context: { sessionID: string; signal: AbortSignal; progress(update: Record<string, unknown>): Promise<void> }) => Promise<{ content: V2Content[]; metadata?: Record<string, unknown> }>;
};
type V2Context = {
  options: Record<string, unknown>;
  storage: { get(key: string): Promise<unknown>; set(key: string, value: unknown): Promise<void> };
  session: {
    get(input: { sessionID: string }): Promise<{ parentID?: string }>;
    synthetic(input: { sessionID: string; text: string; resume?: boolean }): Promise<unknown>;
    hook(name: 'context', callback: (event: { system: { type: 'text'; text: string }[] }) => void): Promise<unknown>;
    form: {
      create(input: { sessionID: string; title: string; fields: Record<string, unknown>[] }): Promise<{ id: string }>;
      get(input: { sessionID: string; formID: string }): Promise<{ state: { status: 'pending' } | { status: 'answered'; answer: Record<string, unknown> } | { status: 'cancelled' } }>;
      cancel(input: { sessionID: string; formID: string; message?: string }): Promise<void>;
    };
  };
  tool: {
    transform(callback: (editor: {
      get(id: string): unknown;
      add(tool: V2Tool): void;
      update(id: string, update: (tool: { execute: V2Tool['execute']; output?: unknown }) => void): void;
    }) => void): Promise<unknown>;
  };
  command: {
    transform(callback: (editor: { add(command: { name: string; description: string; execute(input: { sessionID: string; prompt: { text: string } }): Promise<void> }): void }) => void): Promise<unknown>;
  };
};

async function setup(ctx: V2Context) {
  const options = ctx.options as Options;
  const store: Store = {
    get: async sessionID => (await ctx.storage.get(`session/${sessionID}`)) as Selection | undefined,
    set: (sessionID, selection) => ctx.storage.set(`session/${sessionID}`, selection),
  };
  // Forms show in the session, in the terminal and in OpenCode Desktop, even while a tool call waits on them.
  const forms = ctx.session.form;
  const host: Partial<UI> = {
    async signIn(sessionID, prompt, cancel) {
      const { id } = await forms.create({
        sessionID,
        title: 'Sign in to Tuist',
        fields: [{ key: 'signin', type: 'external', url: prompt.url, title: prompt.userCode ? `Code ${prompt.userCode}` : 'Open Tuist', description: prompt.instruction }],
      });
      let done = false;
      // Dismissing the form stops signing in.
      void (async () => {
        while (!done) {
          const { state } = await forms.get({ sessionID, formID: id });
          if (state.status !== 'pending') return void (done || cancel());
          await new Promise(resolve => setTimeout(resolve, 500));
        }
      })().catch(() => {});
      return () => {
        done = true;
        void forms.cancel({ sessionID, formID: id, message: 'Signed in to Tuist.' }).catch(() => {});
      };
    },
    async choose(sessionID, title, choices, { custom } = {}) {
      const { id } = await forms.create({
        sessionID,
        title,
        fields: [{ key: 'choice', type: 'string', title, required: true, options: choices, ...(custom ? { custom: true, placeholder: custom } : {}) }],
      });
      for (;;) {
        const { state } = await forms.get({ sessionID, formID: id });
        if (state.status === 'answered') return String(state.answer.choice ?? '').trim() || undefined;
        if (state.status === 'cancelled') return undefined;
        await new Promise(resolve => setTimeout(resolve, 300));
      }
    },
  };
  const { sandboxes, run, select, simulator } = core(store, options, sessionID => rootOf(sessionID, async id => (await ctx.session.get({ sessionID: id })).parentID), host);
  const execute = <A>(operation: (sandbox: Sandbox, args: A, call: Call) => Promise<Result>): V2Tool['execute'] => async (input, context) => {
    const call: Call = {
      sessionID: context.sessionID,
      signal: context.signal,
      progress: (title, metadata) => void context.progress({ title, ...metadata }).catch(() => {}),
    };
    return v2Result(await run(operation, input as A, call));
  };
  await ctx.tool.transform(editor => {
    // The built-in tools keep their names, input schemas, descriptions and permissions; only where they run
    // changes. Their declared structured output is dropped: they return text, like the other tools, and
    // Code Mode, which reads structured output, does not call them.
    const builtins: Record<string, (sandbox: Sandbox, args: any, call: Call) => Promise<Result>> = {
      read: tools.read, write: tools.write, edit: tools.edit, patch: tools.patch, glob: tools.glob, grep: tools.grep, shell: tools.shell,
    };
    for (const [name, operation] of Object.entries(builtins)) {
      if (editor.get(name)) {
        editor.update(name, tool => {
          tool.execute = execute(operation);
          tool.output = undefined;
        });
      }
    }
    for (const tool of simulator) {
      editor.add({ name: tool.name, description: tool.description, input: jsonSchema(tool.parameters), options: { codemode: false }, execute: execute(tool.execute) });
    }
    editor.add({
      name: SWITCH.name, description: SWITCH.description, input: jsonSchema(SWITCH.parameters), options: { codemode: false },
      execute: async (input, context) => v2Result(await select(context.sessionID, (input as { target?: string }).target)),
    });
  });
  await ctx.session.hook('context', event => { event.system.push({ type: 'text', text: SYSTEM }); });
  const say = (sessionID: string, text: string) => ctx.session.synthetic({ sessionID, text, resume: false }).catch(() => {});
  await ctx.command.transform(editor => {
    editor.add({
      name: 'tuist-sandbox',
      description: 'Pick the Tuist sandbox for this session: a new macOS or Linux one, or one of your sandboxes',
      async execute({ sessionID, prompt }) {
        const result = await select(sessionID, prompt.text, true).catch((error: Error) => ({ output: String(error.message) }));
        await say(sessionID, result.output);
      },
    });
    editor.add({
      name: 'tuist-login',
      description: 'Sign in to Tuist; shares the session with the tuist CLI',
      async execute({ sessionID }) {
        await say(sessionID, 'Signing in to Tuist in your browser…');
        await sandboxes.signIn(sessionID).then(() => say(sessionID, 'Signed in to Tuist.'), (error: Error) => say(sessionID, error.message));
      },
    });
    editor.add({
      name: 'tuist-sim',
      description: 'Open a link to watch and control the sandbox\'s booted iOS simulator in a browser',
      async execute({ sessionID, prompt }) {
        // sim_boot reuses a booted device of that name, or boots it; the default is the newest Pro iPhone.
        const device = prompt.text.trim() || undefined;
        const text = await sandboxes.use(sessionID, async sandbox => {
          const boot = simulator.find(tool => tool.name === 'sim_boot')!;
          const result = await boot.execute(sandbox, { device }, { sessionID, signal: new AbortController().signal, progress: () => {} });
          return result.metadata?.url ? `${result.output.split('\n')[0]} Watch and control it at ${result.metadata.url}` : result.output;
        }).catch((error: Error) => error.message);
        await say(sessionID, text);
      },
    });
  });
  return () => sandboxes.close();
}

function v2Result(result: Result) {
  const content: V2Content[] = [{ type: 'text', text: result.output }];
  for (const image of result.images ?? []) content.push({ type: 'file', uri: `data:${image.mime};base64,${image.data}`, mime: image.mime });
  return { content, metadata: { title: result.title, ...result.metadata } };
}

function jsonSchema(parameters: Record<string, Parameter>) {
  return {
    type: 'object',
    properties: Object.fromEntries(Object.entries(parameters).map(([name, { type, description, enum: values }]) => [
      name, { type, ...(description ? { description } : {}), ...(values ? { enum: values } : {}) },
    ])),
    required: Object.entries(parameters).filter(([, { optional }]) => !optional).map(([name]) => name),
    additionalProperties: false,
  };
}

// ---------------------------------------------------------------------------------------------
// OpenCode 1 (1.18.29 and later): `server(input, options)` returns hooks and a tool map.

type V1Context = {
  sessionID: string;
  abort: AbortSignal;
  metadata(input: { title?: string; metadata?: Record<string, unknown> }): void;
  ask(input: { permission: string; patterns: string[]; always: string[]; metadata: Record<string, unknown> }): Promise<void>;
};
type V1Input = {
  client: {
    tui: { showToast(input: { body: { title?: string; message: string; variant: 'info' | 'success' | 'warning' | 'error'; duration?: number } }): Promise<unknown> };
    session: { get(input: { path: { id: string } }): Promise<{ data?: { parentID?: string } }> };
  };
};

async function server(input: V1Input, pluginOptions?: Record<string, unknown>) {
  const options = (pluginOptions ?? {}) as Options;
  // OpenCode 1 plugins can't open dialogs, so the sign-in code also shows as a toast.
  const host: Partial<UI> = {
    async signIn(_sessionID, prompt) {
      await input.client.tui.showToast({ body: {
        title: prompt.userCode ? `Tuist sign-in code ${prompt.userCode}` : 'Sign in to Tuist',
        message: `${prompt.instruction} ${prompt.url}`.trim(),
        variant: 'info',
        duration: 120_000,
      } }).catch(() => {});
      return () => {};
    },
  };
  const { sandboxes, run, select, simulator } = core(fileStore(), options, sessionID => rootOf(sessionID, async id => (await input.client.session.get({ path: { id } })).data?.parentID), host);
  const tool = <S extends z.ZodRawShape>(
    description: string,
    args: S,
    operation: (sandbox: Sandbox, args: z.infer<z.ZodObject<S>>, call: Call) => Promise<Result>,
    permission?: (args: z.infer<z.ZodObject<S>>) => { permission: string; patterns: string[] },
  ) => ({
    description,
    args,
    async execute(values: z.infer<z.ZodObject<S>>, context: V1Context) {
      // Asks as the built-in tools do, so the user's permission rules for edits and commands still apply.
      const asked = permission?.(values);
      if (asked) await context.ask({ ...asked, always: ['*'], metadata: {} });
      const call: Call = {
        sessionID: context.sessionID,
        signal: context.abort,
        progress: (title, metadata) => context.metadata({ title, ...(metadata ? { metadata } : {}) }),
      };
      return v1Result(await run(operation, values, call));
    },
  });
  const path = z.string().describe('Path of the file in the sandbox, absolute or relative to its working directory');
  const edit = (values: { filePath: string }) => ({ permission: 'edit', patterns: [values.filePath] });
  const rename = <A, B>(operation: (sandbox: Sandbox, args: B, call: Call) => Promise<Result>, map: (args: A) => B) =>
    (sandbox: Sandbox, args: A, call: Call) => operation(sandbox, map(args), call);
  const toolMap: Record<string, unknown> = {
    read: tool('Read a file or directory in the sandbox. Each line is prefixed with its number as <line>: <content>. Images come back as images. Use offset and limit for large files.', {
      filePath: path,
      offset: z.number().int().min(0).optional().describe('The line to start from (1-based)'),
      limit: z.number().int().min(0).optional().describe('The number of lines to read (defaults to 2000)'),
    }, rename(tools.read, ({ filePath, ...rest }) => ({ path: filePath, ...rest }))),
    write: tool('Write a file in the sandbox, replacing it if it exists. Missing directories are created.', {
      filePath: path, content: z.string().describe('The content to write'),
    }, rename(tools.write, ({ filePath, content }) => ({ path: filePath, content })), edit),
    edit: tool('Replace exact text in a file in the sandbox. oldString must match once unless replaceAll is set.', {
      filePath: path,
      oldString: z.string().describe('The text to replace'),
      newString: z.string().describe('The text to replace it with (must differ from oldString)'),
      replaceAll: z.boolean().optional().describe('Replace every occurrence of oldString (default false)'),
    }, rename(tools.edit, ({ filePath, ...rest }) => ({ path: filePath, ...rest })), edit),
    multiedit: tool('Make several replacements in one file in the sandbox, in order. Each works like edit; if one fails, none is written.', {
      filePath: path,
      edits: z.array(z.object({ oldString: z.string(), newString: z.string(), replaceAll: z.boolean().optional() })).describe('The replacements, applied in order'),
    }, async (sandbox, { filePath, edits }, call) => {
      const file = sandbox.resolve(filePath);
      let content = (await sandbox.session.readTextFile({ path: file, abortSignal: call.signal })) ?? '';
      for (const { oldString, newString, replaceAll } of edits) {
        content = oldString === '' ? newString : tools.replace(content, oldString, newString, replaceAll ?? false);
      }
      await sandbox.session.writeTextFile({ path: file, content, abortSignal: call.signal });
      return { title: file, output: `Made ${edits.length} edits to ${file}.` };
    }, edit),
    apply_patch: tool('Apply a patch to files in the sandbox: *** Begin Patch, then *** Add File: <path> (lines prefixed with +), *** Delete File: <path>, or *** Update File: <path> (optional *** Move to: <path>, then @@ hunks with space, - and + lines), then *** End Patch.', {
      patchText: z.string().describe('The full patch text'),
    }, tools.patch, () => ({ permission: 'edit', patterns: ['*'] })),
    bash: tool('Run a bash command in the sandbox and return its output. Use workdir instead of cd.', {
      command: z.string().describe('The command to run'),
      timeout: z.number().int().positive().optional().describe('Timeout in milliseconds (default 120000)'),
      workdir: z.string().optional().describe('The directory to run in. Defaults to the sandbox\'s working directory.'),
      description: z.string().optional().describe('What the command does, in 5 to 10 words'),
    }, tools.shell, ({ command }) => ({ permission: 'bash', patterns: [command] })),
    glob: tool('Find files in the sandbox whose path matches a glob pattern, such as \"**/*.swift\". Newest first.', {
      pattern: z.string().describe('The glob pattern'),
      path: z.string().optional().describe('The directory to search. Defaults to the working directory.'),
    }, tools.glob),
    grep: tool('Search file contents in the sandbox with a regular expression. Returns paths, line numbers and lines.', {
      pattern: z.string().describe('The regular expression to search for'),
      path: z.string().optional().describe('The directory or file to search. Defaults to the working directory.'),
      include: z.string().optional().describe('Only files matching this glob, such as \"*.{ts,tsx}\"'),
    }, tools.grep),
    list: tool('List a directory in the sandbox.', {
      path: z.string().optional().describe('The directory. Defaults to the working directory.'),
    }, (sandbox, { path: directory }, call) => tools.read(sandbox, { path: directory ?? '.' }, call)),
    [SWITCH.name]: tool(SWITCH.description, {
      target: z.string().optional().describe(SWITCH.parameters.target.description!),
    }, (_sandbox, { target }, call) => select(call.sessionID, target)),
  };
  // tuist_sandbox must not connect before switching, so it bypasses the session's sandbox.
  toolMap[SWITCH.name] = {
    description: SWITCH.description,
    args: { target: z.string().optional().describe(SWITCH.parameters.target.description!) },
    execute: async ({ target }: { target?: string }, context: V1Context) => v1Result(await select(context.sessionID, target)),
  };
  for (const simulatorTool of simulator) {
    toolMap[simulatorTool.name] = tool(simulatorTool.description, zodShape(simulatorTool.parameters), simulatorTool.execute);
  }
  return {
    tool: toolMap,
    async config(config: { command?: Record<string, unknown> }) {
      config.command = {
        'tuist-sandbox': {
          description: 'Pick the Tuist sandbox for this session: /tuist-sandbox macos, linux, or a sandbox ID',
          template: 'Call the tuist_sandbox tool with target \"$ARGUMENTS\" (leave target out if that is empty). If it lists sandboxes, ask me which one to use, or whether to create a macOS or Linux one, then call tuist_sandbox again with my answer. Tell me the result in one sentence.',
        },
        'tuist-sim': {
          description: 'Get a link to watch and control the sandbox\'s iOS simulator in a browser',
          template: 'Call sim_boot to boot or find the iOS simulator in the sandbox, then give me its live view link.',
        },
        ...config.command,
      };
    },
    async 'experimental.chat.system.transform'(_input: unknown, output: { system: string[] }) {
      output.system.push(SYSTEM);
    },
    async dispose() {
      await sandboxes.close();
    },
  };
}

function v1Result(result: Result) {
  return {
    title: result.title,
    output: result.output,
    metadata: result.metadata ?? {},
    ...(result.images?.length ? { attachments: result.images.map(({ mime, data }) => ({ type: 'file' as const, mime, url: `data:${mime};base64,${data}` })) } : {}),
  };
}

function zodShape(parameters: Record<string, Parameter>): z.ZodRawShape {
  return Object.fromEntries(Object.entries(parameters).map(([name, { type, description, optional, enum: values }]) => {
    let schema: z.ZodTypeAny = values ? z.enum(values as [string, ...string[]]) : type === 'number' ? z.number() : z.string();
    if (description) schema = schema.describe(description);
    return [name, optional ? schema.optional() : schema];
  }));
}

/**
 * OpenCode 1 plugins have no storage, so each session's selection is a file under the Tuist state
 * directory, beside the CLI's sign-in lock.
 */
function fileStore(): Store {
  const state = process.env.TUIST_XDG_STATE_HOME ?? process.env.XDG_STATE_HOME;
  const directory = join(state && isAbsolute(state) ? state : join(homedir(), '.local/state'), 'tuist', 'opencode-sandboxes');
  const file = (sessionID: string) => join(directory, `${sessionID.replace(/[^\w-]/g, '_')}.json`);
  return {
    get: async sessionID => {
      const content = await readFile(file(sessionID), 'utf8').catch(() => undefined);
      return content ? JSON.parse(content) as Selection : undefined;
    },
    set: async (sessionID, selection) => {
      await mkdir(directory, { recursive: true });
      const temporary = `${file(sessionID)}.${process.pid}.tmp`;
      await writeFile(temporary, JSON.stringify(selection));
      await rename(temporary, file(sessionID));
    },
  };
}

/** A subagent's session uses the sandbox of the session that started it. */
async function rootOf(sessionID: string, parent: (id: string) => Promise<string | undefined>): Promise<string> {
  let current = sessionID;
  for (let depth = 0; depth < 16; depth++) {
    const next = await parent(current).catch(() => undefined);
    if (!next) return current;
    current = next;
  }
  return current;
}

/** OpenCode 2 reads `id` and `setup`; OpenCode 1 calls `server`. */
export default { id: ID, setup, server };
