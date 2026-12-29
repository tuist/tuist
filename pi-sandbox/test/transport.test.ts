import { expect, test, vi } from 'vitest';
import { daemonTransport } from '../src/transport.js';

test('reassembles fragmented log lines into bytes and closes the daemon stdin', async () => {
  const encode = (text: string) => new TextEncoder().encode(text);
  const logStream = (...chunks: Uint8Array[]) => new ReadableStream<Uint8Array>({
    start(controller) {
      for (const chunk of chunks) controller.enqueue(chunk);
      controller.close();
    },
  });
  const input: number[] = [];
  let exit!: (result: { exitCode: number }) => void;
  const exited = new Promise<{ exitCode: number }>(resolve => { exit = resolve; });
  const spawn = vi.fn(async () => ({
    stdout: logStream(encode('A'), encode('P+A\nAA'), encode('o=\n')),
    stderr: logStream(Uint8Array.of(0xcf), Uint8Array.of(0x80)),
    stdin: new WritableStream<Uint8Array>({
      write(chunk) { input.push(...chunk); },
      close() { exit({ exitCode: 0 }); },
    }),
    wait: () => exited,
    kill: async () => { exit({ exitCode: 1 }); },
  }));
  const output: number[] = [];
  let stderr = '';
  const end = vi.fn();
  const transport = await daemonTransport({ spawn }, '/workspace/pi-env', 'token', {
    data: chunk => output.push(...chunk),
    log: text => { stderr += text; },
    end,
  }, new AbortController().signal);

  transport.write(Uint8Array.of(127, 0, 255));
  await vi.waitFor(() => expect(output).toEqual([0, 255, 128, 0, 10]));
  await transport.close();

  expect(input).toEqual([127, 0, 255]);
  expect(stderr).toBe('π');
  await vi.waitFor(() => expect(end).toHaveBeenCalledWith('Tuist pi-env exited with code 0'));
});
