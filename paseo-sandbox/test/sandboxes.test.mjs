import assert from 'node:assert/strict';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import { setImmediate } from 'node:timers/promises';

delete process.env.TUIST_ACCOUNT_HANDLE;
process.env.TUIST_TOKEN = `controller-only.${Buffer.from(JSON.stringify({ preferred_username: 'personal' })).toString('base64url')}.test`;
process.env.TUIST_URL = 'https://example.invalid';
const { default: contribute } = await import('../index.server.ts');

test('failed pairing survives reload, retries the same machine and only deletes its own host', async (t) => {
  const dataDir = mkdtempSync(join(tmpdir(), 'tuist-paseo-'));
  t.after(() => rmSync(dataDir, { recursive: true }));
  let created = 0,
    deleted = false,
    paired = false;
  t.mock.method(globalThis, 'fetch', async (url, { method, body }) => {
    assert.ok(!body?.includes('controller-only'));
    if (url.endsWith('/api/organizations')) return Response.json({ organizations: [{ name: 'example' }] });
    assert.ok(url.startsWith('https://example.invalid/api/accounts/example/sandboxes'));
    const path = url.split('/sandboxes')[1];
    if (method === 'POST' && !path) {
      assert.equal(JSON.parse(body).platform, 'darwin');
      return Response.json({ id: `mac-${++created}` });
    }
    if (method === 'DELETE' && path === '/mac-1') deleted = true;
    if (path === '/mac-1/exec') {
      const pairing = JSON.parse(body).command.includes('daemon pair');
      if (pairing && !paired) return Response.json({ exit_code: 1, stderr: 'relay unavailable' });
      return Response.json({
        exit_code: 0,
        stdout: pairing ? '{"connectionUri":"relay://secret"}' : '/home/workspace',
      });
    }
    return Response.json({ state: 'running', status: 'running' });
  });
  const hosts = [{ registrationId: 'unrelated' }];
  const handlers = {};
  const load = () =>
    contribute({
      dataDir,
      handle: ({ name }, handler) => {
        handlers[name] = handler;
      },
      paseo: {
        hosts: {
          list: async () => ({ hosts }),
          add: async () => {
            const host = { registrationId: 'mac', status: 'online', serverId: 'server' };
            hosts.push(host);
            return host;
          },
          client: async () => ({ workspaces: { open: async (path) => ({ id: path }) }, dispose() {} }),
          remove: async (id) =>
            hosts.splice(
              hosts.findIndex((h) => h.registrationId === id),
              1,
            ),
        },
      },
    });
  const account = 'example';
  const mac = async () => (await handlers.list({ account })).slots[1];
  load();
  assert.deepEqual(await handlers.accounts(), ['example', 'personal']);
  assert.throws(() => handlers.manage({ account: 'unknown', platform: 'macos', action: 'create' }), /Refresh/);
  await handlers.manage({ account, platform: 'macos', action: 'create' });
  await setImmediate();
  assert.match((await mac()).error, /relay unavailable/);
  assert.equal((await handlers.list({ account: 'personal' })).slots[1].state, 'empty');
  paired = true;
  load();
  await handlers.accounts();
  const target = { account, platform: 'macos', id: (await mac()).id };
  await handlers.manage({ ...target, action: 'resume' });
  await setImmediate();
  assert.equal(created, 1);
  assert.equal((await mac()).workspaceId, '/home/workspace');
  assert.ok(!JSON.stringify(await handlers.list({ account })).includes('secret'));
  await assert.rejects(handlers.manage({ ...target, action: 'delete', id: 'stale' }), /Refresh/);
  assert.equal(deleted, false);
  await handlers.manage({ ...target, action: 'delete' });
  await setImmediate();
  assert.equal(deleted, true);
  assert.deepEqual(hosts, [{ registrationId: 'unrelated' }]);
  assert.equal((await mac()).state, 'empty');
});
