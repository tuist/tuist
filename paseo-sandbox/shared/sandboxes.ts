import { defineRpc } from '@getpaseo/plugin';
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

export const list = defineRpc({
  name: 'list',
  input: z.object({}),
  output: z.object({ account: z.string(), slots: z.array(slot) }),
});

export const manage = defineRpc({
  name: 'manage',
  input: z.object({
    platform,
    action: z.enum(['create', 'resume', 'pause', 'delete', 'simulator']),
    id: z.string().optional(),
  }),
  output: z.object({}),
});

export const simulator = defineRpc({
  name: 'simulator',
  input: z.object({ id: z.string() }),
  output: z.object({ url: z.string() }),
});
