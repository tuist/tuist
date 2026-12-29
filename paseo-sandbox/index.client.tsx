import { useEffect, useState } from 'react';
import { Text, View } from 'react-native';
import type { RpcInput, RpcOutput } from '@getpaseo/plugin';
import {
  openExternalUrl,
  useRpc,
  useSettings,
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
  SettingsSelect,
  SidebarRow,
} from '@getpaseo/plugin/client/ui';
import { accounts, selection, list, manage, simulator, type Slot } from './shared/sandboxes';

function Sandboxes({ theme: { colors }, navigation }: PluginSurfaceProps) {
  const load = useRpc(list);
  const discover = useRpc(accounts);
  const settings = useSettings(selection);
  const [handles, setHandles] = useState<string[]>();
  const saved = settings.status === 'ready' ? settings.values.account : undefined;
  const account = handles?.length === 1 ? handles[0] : saved && handles?.includes(saved) ? saved : undefined;
  const send = useRpc(manage);
  const getPreview = useRpc(simulator);
  const [data, setData] = useState<RpcOutput<typeof list>>();
  const [confirm, setConfirm] = useState<string>();
  const [error, setError] = useState<string>();
  const [refresh, setRefresh] = useState(0);
  const [waiting, setWaiting] = useState<string>();

  useEffect(() => {
    let cancelled = false;
    if (!handles)
      discover({}).then(
        (names) => {
          if (!cancelled) setHandles(names);
        },
        (e) => {
          if (!cancelled) setError(String(e));
        },
      );
    return () => {
      cancelled = true;
    };
  }, [discover, handles, refresh]);

  useEffect(() => {
    if (!account) return;
    const current = account;
    let cancelled = false;
    let timer: ReturnType<typeof setTimeout>;
    async function poll() {
      try {
        const next = await load({ account: current });
        if (cancelled) return;
        setData(next);
        const mac = next.slots.find((s) => s.platform === 'macos');
        if (waiting && !mac?.busy) {
          if (mac?.id === waiting && !mac.error) {
            const { url } = await getPreview({ account: current, id: waiting });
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
  }, [account, load, refresh, getPreview, navigation, waiting]);

  async function run({ platform, id }: Slot, action: RpcInput<typeof manage>['action']) {
    if (!account || account !== data?.account) return;
    setConfirm(undefined);
    setError(undefined);
    try {
      await send({ account, platform, action, ...(id ? { id } : {}) });
      if (action === 'simulator') setWaiting(id);
      setRefresh((n) => n + 1);
    } catch (e) {
      setError(String(e));
    }
  }

  if ((!handles || settings.status === 'loading') && !error) return <Loading />;
  const issue = error || settings.saveError || ('error' in settings && settings.error);
  const deleting = confirm && data?.slots.find((slot) => slot.id === confirm);
  return (
    <ScrollView
      style={{ backgroundColor: colors.surface0 }}
      contentContainerStyle={{ padding: 24, maxWidth: 720, width: '100%', alignSelf: 'center' }}
    >
      <SettingsSection
        title={handles?.length === 1 ? `Billed to ${account}` : 'Sandboxes'}
        trailing={
          <Action
            icon="RefreshCw"
            title="Refresh"
            onPress={() => {
              setError(undefined);
              setHandles(undefined);
              setRefresh((n) => n + 1);
            }}
          />
        }
      >
        {handles && handles.length > 1 && settings.status === 'ready' && (
          <SettingsCard>
            <SettingsSelect
              label="Billing organization"
              value={account ?? ''}
              options={[
                ...(!account ? [{ label: 'Choose an organization', value: '' }] : []),
                ...handles.map((value) => ({ label: value, value })),
              ]}
              disabled={settings.saving}
              onValueChange={(value) => {
                if (!value || value === account) return;
                setConfirm(undefined);
                setWaiting(undefined);
                setError(undefined);
                void settings.save({ account: value }, settings.revision);
              }}
            />
          </SettingsCard>
        )}
        {issue && (
          <Text accessibilityRole="alert" style={{ color: colors.statusDanger }}>
            {issue}
          </Text>
        )}
        {account && data?.account !== account && !issue && <Loading />}
        {data && data.account === account && (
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
        {data && data.account === account && (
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
