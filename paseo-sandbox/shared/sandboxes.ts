import { defineRpc, defineSettings } from '@getpaseo/plugin';
import { z } from 'zod';

const platform = z.enum(['linux', 'macos']);
export type Platform = z.infer<typeof platform>;
const slot = z.object({
  platform,
  id: z.string().optional(),
  state: z.string(),
  busy: z.string().optional(),
  error: z.string().optional(),
  serverId: z.string().optional(),
  workspaceId: z.string().optional(),
});
export type Slot = z.infer<typeof slot>;

export const selection = defineSettings({
  id: 'billing',
  scope: 'device',
  version: 1,
  schema: z.object({ account: z.string().optional() }),
});

export const accounts = defineRpc({ name: 'accounts', input: z.object({}), output: z.array(z.string()) });

export const list = defineRpc({
  name: 'list',
  input: z.object({ account: z.string() }),
  output: z.object({ account: z.string(), slots: z.array(slot) }),
});

export const manage = defineRpc({
  name: 'manage',
  input: z.object({
    account: z.string(),
    platform,
    action: z.enum(['create', 'resume', 'pause', 'delete', 'simulator']),
    id: z.string().optional(),
  }),
  output: z.object({}),
});

export const simulator = defineRpc({
  name: 'simulator',
  input: z.object({ account: z.string(), id: z.string() }),
  output: z.object({ url: z.string() }),
});
