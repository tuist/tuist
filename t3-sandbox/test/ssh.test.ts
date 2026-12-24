import { expect, test } from 'vitest';
import { addHost, removeHost, sshAlias } from '../src/ssh.js';

const own = 'Host *\n  User someone\n\nHost work\n  HostName work.example\n';

test('puts the host first, so a Host * above it cannot set another user', () => {
  const config = addHost(own, 'tuist-linux', 'tuist.run', '5b0c7a52-id');
  expect(config).toBe(`# Added by tuist-t3-sandbox\nHost tuist-linux\n  HostName tuist.run\n  User 5b0c7a52-id\n\n${own}`);
});

test('keeps what a member added to an entry that is still right, and replaces one that is not', () => {
  const edited = addHost(own, 'tuist-linux', 'tuist.run', '5b0c7a52-id').replace('  User 5b0c7a52-id\n', '  User 5b0c7a52-id\n  IdentityFile ~/.ssh/work\n');
  expect(addHost(edited, 'tuist-linux', 'tuist.run', '5b0c7a52-id')).toBe(edited);

  const moved = addHost(edited, 'tuist-linux', 'staging.tuist.run', '5b0c7a52-id');
  expect(moved.match(/Host tuist-linux/g)).toHaveLength(1);
  expect(moved).toContain('  HostName staging.tuist.run\n');
  expect(moved.endsWith(own)).toBe(true);
});

test('removes only its own entry for that host', () => {
  const both = addHost(addHost(own, 'tuist-linux', 'tuist.run', '5b0c7a52-id'), 'tuist-linux-app', 'tuist.run', 'app');
  const left = removeHost(both, 'tuist-linux');
  expect(left).toBe(addHost(own, 'tuist-linux-app', 'tuist.run', 'app'));
  // A host the member wrote with the same name isn't this tool's to delete.
  expect(removeHost('Host tuist-linux\n  User me\n', 'tuist-linux')).toBe('Host tuist-linux\n  User me\n');
});

test('names hosts after the platform, and the sandbox when it is not the default', () => {
  expect(sshAlias('linux', 't3-code-ana', 'ana')).toBe('tuist-linux');
  expect(sshAlias('macos', 't3-code-ana-macos', 'ana')).toBe('tuist-macos');
  expect(sshAlias('macos', 'app', 'ana')).toBe('tuist-macos-app');
});
