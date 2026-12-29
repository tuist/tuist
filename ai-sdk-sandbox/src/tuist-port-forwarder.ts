import { createServer, type Server, type Socket } from 'node:net';
import WebSocket from 'ws';
import type { TuistSandboxClient } from './tuist-sandbox-client.js';

/**
 * A loopback TCP listener that carries each connection to a port in a macOS
 * sandbox over `GET .../ports/:port/connect`, a WebSocket whose binary frames
 * are the TCP bytes, like `kubectl port-forward`. The tunnel authenticates
 * with the account token, unlike the members-only HTTPS URLs of exposed
 * ports, which need a browser sign-in.
 */
export class TuistPortForwarder {
  readonly #server: Server;
  readonly #sockets = new Set<Socket>();
  readonly listening: Promise<number>;

  constructor({
    client,
    sandboxId,
    port,
  }: {
    client: TuistSandboxClient;
    sandboxId: string;
    port: number;
  }) {
    const url = client
      .url(`/${sandboxId}/ports/${port}/connect`)
      .replace(/^http/, 'ws');
    this.#server = createServer(socket => {
      this.#sockets.add(socket);
      socket.on('close', () => this.#sockets.delete(socket));
      socket.pause();
      void client.authorizationHeader().then(
        authorization => tunnel(socket, new WebSocket(url, { headers: { authorization } })),
        () => socket.destroy(),
      );
    });
    // An idle listener must not keep the host process alive.
    this.#server.unref();
    this.listening = new Promise((resolve, reject) => {
      this.#server.once('error', reject);
      this.#server.listen(0, '127.0.0.1', () => {
        resolve((this.#server.address() as { port: number }).port);
      });
    });
  }

  close(): void {
    this.#server.close();
    for (const socket of this.#sockets) socket.destroy();
  }
}

function tunnel(socket: Socket, ws: WebSocket): void {
  ws.binaryType = 'nodebuffer';
  ws.on('open', () => {
    socket.on('data', chunk => ws.send(chunk));
    socket.on('end', () => ws.close(1000));
    socket.resume();
  });
  ws.on('message', (data, isBinary) => {
    if (isBinary) socket.write(data as Buffer);
  });
  ws.on('close', () => socket.end());
  ws.on('unexpected-response', (_request, response) => {
    response.resume();
    socket.destroy(
      new Error(`The sandbox port tunnel was refused with ${response.statusCode}.`),
    );
  });
  ws.on('error', error => socket.destroy(error));
  socket.on('close', () => ws.terminate());
  socket.on('error', () => ws.terminate());
}
