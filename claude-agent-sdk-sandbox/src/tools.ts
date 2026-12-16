import {
  createSdkMcpServer,
  tool,
  type McpSdkServerConfigWithInstance,
  type Options,
} from '@anthropic-ai/claude-agent-sdk';
import type { createTuistNetworkSandboxSession } from '@tuist/ai-sdk-sandbox';
import { z } from 'zod';

/** A Tuist sandbox session from `@tuist/ai-sdk-sandbox`. */
export type TuistSandboxSession = Awaited<ReturnType<typeof createTuistNetworkSandboxSession>>;

export type TuistSandboxToolOptions = {
  /** Name of the in-process MCP server; tools are called `mcp__<name>__Bash` and so on. Defaults to `tuist`. */
  serverName?: string;
  /** Environment variables added to every Bash command, such as credentials the agent needs. */
  env?: Record<string, string>;
  /** Bash timeout when the model passes none. Defaults to 10 minutes; the model may ask for up to 60. */
  bashTimeoutMs?: number;
  /** Characters of command output returned to the model; longer output keeps its start and end. Defaults to 30000. */
  maxOutputLength?: number;
  /** Extra context for the system prompt, such as what the repository holds. */
  instructions?: string;
};

/** What to pass to `query()` so the agent's shell and file work runs in the sandbox. */
export type TuistSandboxTools = {
  /** `{ [serverName]: server }`, for `options.mcpServers`. */
  mcpServers: Record<string, McpSdkServerConfigWithInstance>;
  /** The sandbox tools' full names, for `options.allowedTools`. */
  allowedTools: string[];
  /** Routes Claude Code's built-in tool names to the sandbox tools, for `options.toolAliases`. */
  toolAliases: Record<string, string>;
  /** Describes the sandbox and how to use its tools, for `systemPrompt.append`. */
  instructions: string;
  /**
   * Ready to spread into `query({ options })`: built-in tools off, the sandbox
   * tools allowed without prompts, no host settings or CLAUDE.md, and the
   * Claude Code system prompt with the sandbox appended.
   */
  options: Pick<
    Options,
    'tools' | 'mcpServers' | 'allowedTools' | 'toolAliases' | 'settingSources' | 'systemPrompt'
  >;
};

const TOOL_NAMES = ['Bash', 'Read', 'Write', 'Edit'] as const;
const DEFAULT_BASH_TIMEOUT_MS = 10 * 60_000;
const MAX_BASH_TIMEOUT_MS = 60 * 60_000;
const DEFAULT_MAX_OUTPUT = 30_000;
const DEFAULT_READ_LINES = 2000;
const MAX_LINE_LENGTH = 2000;
// The Messages API takes images up to 5 MB once base64 encoded.
const MAX_IMAGE_BYTES = 3_750_000;
const IMAGE_TYPES: Record<string, string> = {
  png: 'image/png',
  jpg: 'image/jpeg',
  jpeg: 'image/jpeg',
  gif: 'image/gif',
  webp: 'image/webp',
};

/**
 * Builds Claude Agent SDK tools over a Tuist sandbox session: `Bash`, `Read`,
 * `Write` and `Edit`, shaped like Claude Code's built-in tools, served by an
 * in-process MCP server.
 */
export function createSandboxTools(
  session: TuistSandboxSession,
  {
    serverName = 'tuist',
    env,
    bashTimeoutMs = DEFAULT_BASH_TIMEOUT_MS,
    maxOutputLength = DEFAULT_MAX_OUTPUT,
    instructions: extraInstructions,
  }: TuistSandboxToolOptions = {},
): TuistSandboxTools {
  const sandbox = session.restricted();
  const workingDirectory = session.defaultWorkingDirectory;
  const darwin = sandbox.description.includes('macOS');

  const bash = tool(
    'Bash',
    `Runs a bash command in the sandbox and returns its output and exit code. Each call starts a new shell in ${workingDirectory}, so \`cd\` and exported variables do not carry over: chain them, as in \`cd App && make\`. Times out after ${Math.round(bashTimeoutMs / 60_000)} minutes unless you pass timeout (milliseconds, up to ${MAX_BASH_TIMEOUT_MS / 60_000} minutes) for long builds and test runs. Output longer than ${maxOutputLength} characters keeps its beginning and end.`,
    {
      command: z.string().describe('The command to run'),
      timeout: z
        .number()
        .int()
        .min(1000)
        .max(MAX_BASH_TIMEOUT_MS)
        .optional()
        .describe(`Timeout in milliseconds, up to ${MAX_BASH_TIMEOUT_MS}`),
      description: z.string().optional().describe('What the command does, in 5 to 10 words'),
    },
    async ({ command, timeout }, extra) => {
      const process = await sandbox.spawn({ command, ...(env ? { env } : {}) });
      let timedOut = false;
      const kill = () => void Promise.resolve(process.kill()).catch(() => {});
      const timer = setTimeout(() => {
        timedOut = true;
        kill();
      }, timeout ?? bashTimeoutMs);
      const signal = (extra as { signal?: AbortSignal } | undefined)?.signal;
      signal?.addEventListener('abort', kill, { once: true });
      try {
        const [{ exitCode }, stdout, stderr] = await Promise.all([
          process.wait(),
          collect(process.stdout, maxOutputLength),
          collect(process.stderr, maxOutputLength),
        ]);
        const parts = [stdout, stderr].filter(part => part !== '');
        if (timedOut) parts.push(`Command timed out after ${timeout ?? bashTimeoutMs} ms and was stopped.`);
        else if (exitCode !== 0) parts.push(`Exit code ${exitCode}`);
        return text(parts.join('\n') || '(no output)', exitCode !== 0);
      } finally {
        clearTimeout(timer);
        signal?.removeEventListener('abort', kill);
      }
    },
  );

  const read = tool(
    'Read',
    `Reads a file in the sandbox. Text comes back with line numbers (\`cat -n\` style), ${DEFAULT_READ_LINES} lines from offset at most; pass offset and limit for other parts of long files. PNG, JPEG, GIF and WebP files come back as images you can see, such as simulator screenshots. Relative paths resolve against ${workingDirectory}.`,
    {
      file_path: z.string().describe('Path of the file to read'),
      offset: z.number().int().min(1).optional().describe('Line number to start at, from 1'),
      limit: z.number().int().min(1).optional().describe('Number of lines to read'),
    },
    async ({ file_path, offset = 1, limit = DEFAULT_READ_LINES }) => {
      const bytes = await sandbox.readBinaryFile({ path: file_path });
      if (bytes == null) return text(`File does not exist: ${file_path}`, true);
      const mimeType = IMAGE_TYPES[file_path.split('.').pop()?.toLowerCase() ?? ''];
      if (mimeType) {
        if (bytes.byteLength > MAX_IMAGE_BYTES) {
          return text(
            `${file_path} is ${bytes.byteLength} bytes, over the ${MAX_IMAGE_BYTES}-byte image limit. Scale it down first${darwin ? ', for example with `sips --resampleWidth 1200 <in> --out <out>`' : ''}.`,
            true,
          );
        }
        return { content: [{ type: 'image', data: Buffer.from(bytes).toString('base64'), mimeType }] };
      }
      if (bytes.subarray(0, 8000).includes(0)) {
        return text(`${file_path} is a binary file (${bytes.byteLength} bytes). Inspect it with Bash, for example \`file\` or \`xxd | head\`.`, true);
      }
      const lines = Buffer.from(bytes).toString('utf-8').split('\n');
      if (lines.at(-1) === '') lines.pop();
      if (lines.length === 0) return text(`${file_path} is empty.`);
      if (offset > lines.length) return text(`${file_path} has ${lines.length} lines; offset ${offset} is past the end.`, true);
      const shown = lines.slice(offset - 1, offset - 1 + limit).map((line, index) => {
        const cut = line.length > MAX_LINE_LENGTH ? `${line.slice(0, MAX_LINE_LENGTH)}… (line cut)` : line;
        return `${String(offset + index).padStart(6)}\t${cut}`;
      });
      const rest = lines.length - (offset - 1 + shown.length);
      if (rest > 0) shown.push(`… ${rest} more lines; read on with offset ${offset + shown.length}.`);
      return text(shown.join('\n'));
    },
    { annotations: { readOnlyHint: true } },
  );

  const write = tool(
    'Write',
    `Writes a file in the sandbox, replacing it if it exists and creating missing parent directories. Prefer Edit for changes to existing files. Relative paths resolve against ${workingDirectory}.`,
    {
      file_path: z.string().describe('Path of the file to write'),
      content: z.string().describe('The full content of the file'),
    },
    async ({ file_path, content }) => {
      await sandbox.writeTextFile({ path: file_path, content });
      return text(`Wrote ${Buffer.byteLength(content)} bytes to ${file_path}.`);
    },
    { annotations: { readOnlyHint: false, destructiveHint: true } },
  );

  const edit = tool(
    'Edit',
    `Replaces exact text in a file in the sandbox. old_string must match the file exactly, including indentation, and appear once unless replace_all is true. Read the file first; the line-number prefixes from Read are not part of the file. Relative paths resolve against ${workingDirectory}.`,
    {
      file_path: z.string().describe('Path of the file to edit'),
      old_string: z.string().describe('The exact text to replace'),
      new_string: z.string().describe('The text to put in its place'),
      replace_all: z.boolean().optional().describe('Replace every occurrence; defaults to false'),
    },
    async ({ file_path, old_string, new_string, replace_all = false }) => {
      if (old_string === new_string) return text('old_string and new_string are the same; nothing to change.', true);
      if (old_string === '') return text('old_string is empty. Use Write to create a file.', true);
      const current = await sandbox.readTextFile({ path: file_path });
      if (current == null) return text(`File does not exist: ${file_path}. Use Write to create it.`, true);
      const count = current.split(old_string).length - 1;
      if (count === 0) return text(`old_string was not found in ${file_path}. Read the file and copy the text exactly.`, true);
      if (count > 1 && !replace_all) {
        return text(`old_string appears ${count} times in ${file_path}. Add surrounding lines to make it unique, or pass replace_all.`, true);
      }
      const updated = replace_all
        ? current.split(old_string).join(new_string)
        : current.replace(old_string, () => new_string);
      await sandbox.writeTextFile({ path: file_path, content: updated });
      return text(`Edited ${file_path}: replaced ${replace_all ? count : 1} occurrence${(replace_all ? count : 1) === 1 ? '' : 's'}.`);
    },
    { annotations: { readOnlyHint: false, destructiveHint: true } },
  );

  const server = createSdkMcpServer({
    name: serverName,
    version: '1.0.0',
    tools: [bash, read, write, edit],
    alwaysLoad: true,
  });
  const qualified = (name: string) => `mcp__${serverName}__${name}`;
  const allowedTools = TOOL_NAMES.map(qualified);
  const toolAliases = Object.fromEntries(TOOL_NAMES.map(name => [name, qualified(name)]));

  const instructions = [
    `Every shell command and file operation runs in a remote Tuist sandbox through the ${allowedTools.join(', ')} tools, and your working directory is ${workingDirectory} in that sandbox. The working directory, platform, OS version and git status that the environment section of this prompt lists belong to the machine that runs you, which your tools cannot reach: ignore them and use the sandbox details below.`,
    sandbox.description,
    `Each Bash call starts a new shell in ${workingDirectory}; \`cd\` and exported variables do not carry over between calls. Bash runs up to ${MAX_BASH_TIMEOUT_MS / 60_000} minutes when you pass timeout.`,
    ...(darwin
      ? [
          "For Xcode work: find schemes with `xcodebuild -list`, simulators with `xcrun simctl list devices available`, then build and test with `xcodebuild -scheme <scheme> -destination 'platform=iOS Simulator,name=<device>' test`. Add `-quiet`, or pipe through `tail -n 80`, to keep logs short. For a Swift package, `swift build` and `swift test` work too. To see an app, boot a simulator, install and launch it with `xcrun simctl`, take a screenshot with `xcrun simctl io booted screenshot /tmp/screen.png`, and Read the PNG.",
        ]
      : []),
    ...(extraInstructions ? [extraInstructions] : []),
  ].join('\n\n');

  const mcpServers = { [serverName]: server };
  return {
    mcpServers,
    allowedTools,
    toolAliases,
    instructions,
    options: {
      tools: [],
      mcpServers,
      allowedTools,
      toolAliases,
      settingSources: [],
      systemPrompt: { type: 'preset', preset: 'claude_code', append: instructions },
    },
  };
}

function text(value: string, isError = false) {
  return { content: [{ type: 'text' as const, text: value }], ...(isError ? { isError: true } : {}) };
}

/** Reads a stream to text, keeping the first fifth and the last four fifths of `limit` characters. */
async function collect(stream: ReadableStream<Uint8Array>, limit: number): Promise<string> {
  const headLimit = Math.floor(limit / 5);
  const tailLimit = limit - headLimit;
  const decoder = new TextDecoder();
  let head = '';
  let tail = '';
  let dropped = 0;
  const append = (chunk: string) => {
    if (head.length < headLimit) {
      const take = chunk.slice(0, headLimit - head.length);
      head += take;
      chunk = chunk.slice(take.length);
    }
    tail += chunk;
    if (tail.length > tailLimit * 2) {
      dropped += tail.length - tailLimit;
      tail = tail.slice(-tailLimit);
    }
  };
  for await (const chunk of stream) append(decoder.decode(chunk, { stream: true }));
  append(decoder.decode());
  if (tail.length > tailLimit) {
    dropped += tail.length - tailLimit;
    tail = tail.slice(-tailLimit);
  }
  return dropped > 0 ? `${head}\n… ${dropped} characters cut …\n${tail}` : head + tail;
}
