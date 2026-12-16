import {
  DEFAULT_SANDBOX_ARCHIVE_LIMITS,
  SandboxArchiveError,
  type SandboxArchiveLimits,
  type WorkspaceArchiveData,
} from '@openai/agents-core/sandbox';

const BLOCK = 512;

export function archiveBytes(data: WorkspaceArchiveData): Uint8Array {
  if (typeof data === 'string') return Buffer.from(data, 'base64');
  return data instanceof Uint8Array ? data : new Uint8Array(data);
}

/**
 * Checks a workspace tar before it is extracted in the sandbox: only regular
 * files and directories, every path inside the workspace. Links could point
 * an extraction outside the workspace, so they are refused, as the SDK's
 * other clients do.
 */
export function validateWorkspaceTar(
  archive: Uint8Array,
  limits?: SandboxArchiveLimits | null,
): void {
  const maxInputBytes =
    limits === null
      ? null
      : (limits?.maxInputBytes ?? DEFAULT_SANDBOX_ARCHIVE_LIMITS.maxInputBytes);
  const maxMembers =
    limits === null
      ? null
      : (limits?.maxMembers ?? DEFAULT_SANDBOX_ARCHIVE_LIMITS.maxMembers);
  if (maxInputBytes != null && archive.byteLength > maxInputBytes) {
    throw new SandboxArchiveError(
      `The workspace archive is ${archive.byteLength} bytes, over the ${maxInputBytes}-byte limit.`,
    );
  }
  let offset = 0;
  let members = 0;
  let longName: string | undefined;
  let paxPath: string | undefined;
  while (offset + BLOCK <= archive.byteLength) {
    const header = archive.subarray(offset, offset + BLOCK);
    if (header.every((byte) => byte === 0)) return;
    const size = parseOctal(header.subarray(124, 136));
    const type = String.fromCharCode(header[156] || 48);
    const body = archive.subarray(offset + BLOCK, offset + BLOCK + size);
    offset += BLOCK + Math.ceil(size / BLOCK) * BLOCK;
    if (type === 'L') {
      longName = cString(body);
      continue;
    }
    if (type === 'x') {
      paxPath = /(?:^|\n)\d+ path=([^\n]*)\n/u.exec(
        Buffer.from(body).toString('utf8'),
      )?.[1];
      continue;
    }
    if (type === 'g') continue;
    const prefix = cString(header.subarray(345, 500));
    const name =
      paxPath ??
      longName ??
      (prefix ? `${prefix}/` : '') + cString(header.subarray(0, 100));
    longName = undefined;
    paxPath = undefined;
    if (type !== '0' && type !== '5' && type !== '7') {
      throw new SandboxArchiveError(
        `The workspace archive holds "${name}", which is not a regular file or directory.`,
      );
    }
    if (
      name.startsWith('/') ||
      name.split('/').some((segment) => segment === '..')
    ) {
      throw new SandboxArchiveError(
        `The workspace archive holds "${name}", which is outside the workspace.`,
      );
    }
    members += 1;
    if (maxMembers != null && members > maxMembers) {
      throw new SandboxArchiveError(
        `The workspace archive holds more than ${maxMembers} members.`,
      );
    }
  }
}

function cString(bytes: Uint8Array): string {
  const end = bytes.indexOf(0);
  return Buffer.from(end === -1 ? bytes : bytes.subarray(0, end)).toString(
    'utf8',
  );
}

function parseOctal(bytes: Uint8Array): number {
  const text = cString(bytes).trim();
  return text ? parseInt(text, 8) : 0;
}
