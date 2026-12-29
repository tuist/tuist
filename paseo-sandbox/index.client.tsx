import { useEffect, useState } from 'react';
import { Text, View } from 'react-native';
import type { RpcInput, RpcOutput } from '@getpaseo/plugin';
import {
  openExternalUrl,
  useRpc,
  type PluginClientContext,
  type PluginSidebarItemProps,
  type PluginSurfaceProps,
} from '@getpaseo/plugin/client';
import {
  Action,
  Loading,
  Modal,
  ScrollView,
  SettingsAction,
  SettingsCard,
  SettingsRow,
  SettingsSection,
  SidebarRow,
} from '@getpaseo/plugin/client/ui';
import { list, manage, simulator, type Slot } from './shared/sandboxes';

function Sandboxes({ theme: { colors }, navigation }: PluginSurfaceProps) {
  const load = useRpc(list);
  const send = useRpc(manage);
  const getPreview = useRpc(simulator);
  const [data, setData] = useState<RpcOutput<typeof list>>();
  const [confirm, setConfirm] = useState<string>();
  const [error, setError] = useState<string>();
  const [refresh, setRefresh] = useState(0);
  const [waiting, setWaiting] = useState<string>();

  useEffect(() => {
    let cancelled = false;
    let timer: ReturnType<typeof setTimeout>;
    async function poll() {
      try {
        const next = await load({});
        if (cancelled) return;
        setData(next);
        const mac = next.slots.find((s) => s.platform === 'macos');
        if (waiting && !mac?.busy) {
          if (mac?.id === waiting && !mac.error) {
            const { url } = await getPreview({ id: waiting });
            if (cancelled) return;
            if (navigation?.openBrowser && mac.workspaceId && mac.serverId) {
              navigation.openBrowser({ url, workspaceId: mac.workspaceId, serverId: mac.serverId });
            } else await openExternalUrl(url);
          }
          setWaiting(undefined);
        }
        timer = setTimeout(poll, next.slots.some((s) => s.busy) ? 2000 : 30000);
      } catch (e) {
        if (!cancelled) setError(String(e));
      }
    }
    void poll();
    return () => {
      cancelled = true;
      clearTimeout(timer);
    };
  }, [load, refresh, getPreview, navigation, waiting]);

  async function run({ platform, id }: Slot, action: RpcInput<typeof manage>['action']) {
    setConfirm(undefined);
    setError(undefined);
    try {
      await send({ platform, action, ...(id ? { id } : {}) });
      if (action === 'simulator') setWaiting(id);
      setRefresh((n) => n + 1);
    } catch (e) {
      setError(String(e));
    }
  }

  if (!data && !error) return <Loading />;
  const deleting = confirm && data?.slots.find((slot) => slot.id === confirm);
  return (
    <ScrollView
      style={{ backgroundColor: colors.surface0 }}
      contentContainerStyle={{ padding: 24, maxWidth: 720, width: '100%', alignSelf: 'center' }}
    >
      <SettingsSection
        title={data ? `Billed to ${data.account}` : 'Sandboxes'}
        trailing={
          <Action
            icon="RefreshCw"
            title="Refresh"
            onPress={() => {
              setError(undefined);
              setRefresh((n) => n + 1);
            }}
          />
        }
      >
        {error && (
          <Text accessibilityRole="alert" style={{ color: colors.statusDanger }}>
            {error}
          </Text>
        )}
        {data && (
          <SettingsCard>
            {data.slots.map((slot) => {
              const { platform, state, id, workspaceId, serverId, busy } = slot;
              const ready = state === 'online' && workspaceId && serverId;
              const label = platform === 'linux' ? 'Linux' : 'macOS';
              const hint = platform === 'linux' ? 'Shell, Git and Codex' : 'Xcode, iOS Simulator and Codex';
              if (busy) return <SettingsRow key={platform} label={label} hint={busy} />;
              if (!id)
                return (
                  <SettingsAction
                    key={platform}
                    label={label}
                    hint={hint}
                    error={slot.error}
                    actionLabel="Create"
                    onPress={() => run(slot, 'create')}
                  />
                );
              return (
                <SettingsRow
                  key={platform}
                  label={label}
                  hint={state.charAt(0).toUpperCase() + state.slice(1)}
                  error={slot.error}
                >
                  <View style={{ flexDirection: 'row', gap: 4, flexWrap: 'wrap' }}>
                    {ready && navigation ? (
                      <Action
                        title="Open workspace"
                        icon="FolderOpen"
                        onPress={() => navigation.openWorkspace({ workspaceId, serverId, focusHost: true })}
                      />
                    ) : (
                      state !== 'missing' && <Action title="Resume" icon="Play" onPress={() => run(slot, 'resume')} />
                    )}
                    {ready && platform === 'macos' && (
                      <Action title="Simulator" icon="Smartphone" onPress={() => run(slot, 'simulator')} />
                    )}
                    {!['paused', 'archived', 'missing'].includes(state) && (
                      <Action title="Pause" icon="Pause" onPress={() => run(slot, 'pause')} />
                    )}
                    <Action title="Delete" icon="Trash2" onPress={() => setConfirm(id)} />
                  </View>
                </SettingsRow>
              );
            })}
          </SettingsCard>
        )}
        {data && (
          <Text style={{ color: colors.foregroundMuted, fontSize: 13, lineHeight: 18 }}>
            Sessions run for up to 6 hours, even after you close Paseo. Pause a sandbox to stop compute charges.
          </Text>
        )}
      </SettingsSection>
      {deleting && (
        <Modal
          title={`Delete ${deleting.platform === 'linux' ? 'Linux' : 'macOS'} sandbox?`}
          open
          onOpenChange={(open) => {
            if (!open) setConfirm(undefined);
          }}
        >
          <Modal.Content>
            <SettingsCard>
              <SettingsAction
                label="All files and agent history will be permanently deleted."
                actionLabel="Delete permanently"
                onPress={() => run(deleting, 'delete')}
              />
            </SettingsCard>
          </Modal.Content>
        </Modal>
      )}
    </ScrollView>
  );
}

function Sidebar({ currentScreen, openScreen }: PluginSidebarItemProps) {
  return (
    <SidebarRow
      icon="Server"
      active={currentScreen?.screenId === 'sandboxes'}
      onPress={() => openScreen({ screenId: 'sandboxes' })}
    />
  );
}

export default function contribute(client: PluginClientContext) {
  client.addScreen({ id: 'sandboxes', title: 'Tuist Sandboxes', Component: Sandboxes });
  client.addSidebarHeaderItem({ id: 'tuist', title: 'Tuist Sandboxes', Component: Sidebar });
  return () => {};
}
