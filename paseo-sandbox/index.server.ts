import { randomUUID, createHash } from 'node:crypto';
import { readFileSync, writeFileSync, renameSync } from 'node:fs';
import { join } from 'node:path';
import { setTimeout as sleep } from 'node:timers/promises';
import type { PluginServerContext } from '@getpaseo/plugin/server';
import type { RpcInput } from '@getpaseo/plugin';
import { accounts, list, manage, simulator, type Platform, type Slot } from './shared/sandboxes.ts';
import { accounts as discover, origin, sandboxes, environment, install, pair, serve } from './server/tuist.ts';

type Machine = { id: string; registrationId?: string; workspaceId?: string; commandId?: string };
const seconds = 6 * 3600;

export default function contribute(server: PluginServerContext) {
  const controllers = new Map<string, ReturnType<typeof controller>>();
  let available: string[] = [];
  server.handle(accounts, async () => {
    available = await discover();
    return available;
  });
  function forAccount(account: string) {
    if (!available.includes(account)) throw new Error('Refresh the account list.');
    if (!controllers.has(account)) controllers.set(account, controller(server, account));
    return controllers.get(account)!;
  }
  server.handle(list, ({ account }) => forAccount(account).load());
  server.handle(manage, (input) => forAccount(input.account).run(input));
  server.handle(simulator, ({ account, id }) => forAccount(account).preview(id));
  return () => {};
}

function controller(server: PluginServerContext, account: string) {
  const { request, exec } = sandboxes(account);
  const { hosts } = server.paseo;
  const scope = createHash('sha256').update(`${origin}/${account}`).digest('hex');
  const file = join(server.dataDir, `${scope}.json`);
  let machines: Partial<Record<Platform, Machine>> = {};
  try {
    machines = JSON.parse(readFileSync(file, 'utf8'));
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code !== 'ENOENT') throw error;
  }
  function save() {
    writeFileSync(`${file}.tmp`, JSON.stringify(machines), { mode: 0o600 });
    renameSync(`${file}.tmp`, file);
  }
  const busy: Partial<Record<Platform, string>> = {};
  const errors: Partial<Record<Platform, string>> = {};
  let preview: string | undefined;

  async function load() {
    const { hosts: all } = await hosts.list();
    const slots = await Promise.all(
      (['linux', 'macos'] as const).map(async (platform): Promise<Slot> => {
        const machine = machines[platform];
        const host = all.find((h) => h.registrationId === machine?.registrationId);
        const info =
          machine &&
          (await request<{ state: string }>('GET', `/${machine.id}`).catch((error) => {
            if (error.status === 404) return { state: 'missing' };
            throw error;
          }));
        return {
          platform,
          id: machine?.id,
          busy: busy[platform],
          error: errors[platform],
          state: info?.state === 'running' ? (host?.status ?? 'unpaired') : (info?.state ?? 'empty'),
          serverId: host?.status === 'online' ? (host.serverId ?? undefined) : undefined,
          workspaceId: machine?.workspaceId,
        };
      }),
    );
    return { account, slots };
  }

  async function connect(platform: Platform, machine: Machine) {
    const { id } = machine;
    busy[platform] = machine.registrationId ? 'Resuming workspace…' : 'Installing Paseo and Codex…';
    const cwd = await exec(id, install);
    // A pause can restore processes from memory but mark their command records lost. Track the
    // restored daemon until it exits so the idle reaper doesn't freeze an active workspace.
    const command =
      machine.commandId &&
      (await request<{ status: string }>('GET', `/${id}/commands/${machine.commandId}`).catch((error) => {
        if (error.status !== 404) throw error;
      }));
    if (!command || command.status !== 'running') {
      await request('POST', `/${id}/extend`, { lifetime_seconds: seconds });
      const commandId = randomUUID();
      await request('POST', `/${id}/commands`, {
        id: commandId,
        timeout_ms: seconds * 1000,
        command: serve,
      });
      machine.commandId = commandId;
      save();
    }
    busy[platform] = 'Connecting to Paseo…';
    const { connectionUri } = JSON.parse(await exec(id, pair));
    if (!connectionUri?.startsWith('relay://')) throw new Error('Paseo did not return a relay connection.');
    const existing = (await hosts.list()).hosts.find((h) => h.registrationId === machine.registrationId);
    const host = existing
      ? await hosts.update(existing.registrationId, { connection: connectionUri, enabled: true })
      : await hosts.add({
          connection: connectionUri,
          label: platform === 'linux' ? 'Tuist Linux' : 'Tuist macOS',
          sourceKey: id,
        });
    machine.registrationId = host.registrationId;
    save();
    for (let i = 0; i < 60; i++) {
      const current = (await hosts.list()).hosts.find((h) => h.registrationId === host.registrationId);
      if (current?.status === 'online' && current.serverId) {
        const remote = await hosts.client(current.serverId);
        try {
          machine.workspaceId = (await remote.workspaces.open(cwd)).id;
          save();
          return;
        } finally {
          await remote.dispose();
        }
      }
      await sleep(1000);
    }
    throw new Error('Host did not connect. Check relay access and retry.');
  }

  async function operate(platform: Platform, action: string) {
    if (action === 'create') {
      const { id } = await request<Machine>('POST', '', {
        name: `paseo-${platform}-${randomUUID().slice(0, 8)}`,
        platform: platform === 'linux' ? 'linux' : 'darwin',
        lifetime_seconds: seconds,
      });
      machines[platform] = { id };
      save();
    }
    const machine = machines[platform]!;
    const { id, registrationId } = machine;
    if (platform === 'macos') preview = undefined;
    if (action === 'delete') {
      await request('DELETE', `/${id}`).catch((error) => {
        if (error.status !== 404) throw error;
      });
      if (registrationId && (await hosts.list()).hosts.some((h) => h.registrationId === registrationId))
        await hosts.remove(registrationId);
      delete machines[platform];
      save();
    } else if (action === 'pause') {
      await request('POST', `/${id}/pause`);
      if (registrationId) await hosts.update(registrationId, { enabled: false });
    } else if (action === 'simulator') {
      busy[platform] = 'Booting iPhone…';
      const token = await exec(
        id,
        `${environment}
device=$(xcrun simctl list devices available -j | /opt/homebrew/bin/jq -r '[.devices[][] | select(.name | startswith("iPhone"))] | sort_by(.state != "Booted") | first.udid // empty')
test -n "$device" || { echo 'No iPhone runtime installed' >&2; exit 1; }
xcrun simctl bootstatus "$device" -b >&2
umask 077
test -s ~/.paseo-sim-token || openssl rand -hex 32 > ~/.paseo-sim-token
export SERVE_SIM_AUTH_TOKEN=$(cat ~/.paseo-sim-token)
npx -y serve-sim@0.1.49 --detach -p 3200 --exit-on-simulator-shutdown "$device" >&2
printf %s "$SERVE_SIM_AUTH_TOKEN"`,
      );
      if (!/^[a-f0-9]{64}$/.test(token)) throw new Error('Simulator did not start.');
      const port = await request<{ access_url: string }>('PUT', `/${id}/ports/3200?visibility=members`);
      preview = `${port.access_url}#token=${token}`;
    } else await connect(platform, machine);
  }

  // Provisioning can outlast a client RPC. Keep progress available across screen changes.
  async function run({ platform, action, id }: RpcInput<typeof manage>) {
    if (busy[platform]) throw new Error('Another action is in progress.');
    if (machines[platform]?.id !== id || (action === 'create') !== !id) throw new Error('Refresh the sandbox list.');
    if (action === 'simulator' && platform !== 'macos') throw new Error('Choose macOS for Simulator.');
    busy[platform] = {
      create: 'Creating sandbox…',
      pause: 'Pausing…',
      delete: 'Deleting…',
      resume: 'Resuming…',
      simulator: 'Starting simulator…',
    }[action];
    delete errors[platform];
    void operate(platform, action)
      .catch((error) => {
        errors[platform] = error.message;
      })
      .finally(() => {
        delete busy[platform];
      });
    return {};
  }
  async function getPreview(id: string) {
    if (id !== machines.macos?.id || !preview) throw new Error('Start the simulator first.');
    return { url: preview };
  }
  return { load, run, preview: getPreview };
}
