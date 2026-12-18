import { socket } from '@kit.NetworkKit';
import { util } from '@kit.ArkTS';
import { accessibilityProvider } from './AccessibilityProvider';
import { AccessibilityTree } from './AccessibilityTree';
import {
  ACCESSIBILITY_RPC_PORT,
  GesturePathData,
  RpcRequest,
  RpcResponse,
} from './AccessibilityModels';

export class AccessibilityRpcServer {
  private server?: socket.TCPSocketServer;
  private readonly tree = new AccessibilityTree();
  private readonly decoder = util.TextDecoder.create('utf-8');

  async start(): Promise<void> {
    await this.stop();
    this.server = socket.constructTCPSocketServerInstance();
    this.server.on('connect', (connection: socket.TCPSocketConnection) => {
      let raw = new Uint8Array(0);
      connection.on('message', (info: socket.SocketMessageInfo) => {
        const chunk = new Uint8Array(info.message);
        const merged = new Uint8Array(raw.byteLength + chunk.byteLength);
        merged.set(raw, 0);
        merged.set(chunk, raw.byteLength);
        raw = merged;
        let newline = -1;
        for (let i = 0; i < raw.byteLength; i++) {
          if (raw[i] === 10) {
            newline = i;
            break;
          }
        }
        if (newline < 0) {
          return;
        }
        const line = this.decoder.decodeToString(raw.slice(0, newline));
        raw = raw.slice(newline + 1);
        this.dispatch(connection, line);
      });
      connection.on('error', () => {});
      connection.on('close', () => {});
    });
    this.server.on('error', () => {});
    await this.server.listen({ address: '127.0.0.1', port: ACCESSIBILITY_RPC_PORT, family: 1 });
  }

  async stop(): Promise<void> {
    if (this.server !== undefined) {
      try {
        await this.server.close();
      } catch (error) {
        // Server already closed.
      }
      this.server = undefined;
    }
  }

  private async dispatch(connection: socket.TCPSocketConnection, line: string): Promise<void> {
    let requestId = 0;
    let response: RpcResponse;
    try {
      const parsed = JSON.parse(line) as RpcRequest;
      requestId = parsed.id;
      const result = await this.handle(parsed.method, parsed.args ?? {});
      response = { id: requestId, ok: true, result };
    } catch (error) {
      response = { id: requestId, ok: false, error: this.messageOf(error as Object) };
    }
    try {
      const payload = JSON.stringify(response) + '\n';
      await connection.send({ data: payload, encoding: 'UTF-8' });
    } catch (error) {
      // Peer closed the connection.
    }
    try {
      await connection.close();
    } catch (error) {
      // Already closed.
    }
  }

  private requireArg(args: Record<string, Object>, name: string): string {
    const value = args[name];
    if (typeof value !== 'string') {
      throw new Error(`Missing RPC argument: ${name}`);
    }
    return value as string;
  }

  private requireNumberArg(args: Record<string, Object>, name: string): number {
    const value = args[name];
    if (typeof value !== 'number') {
      throw new Error(`Missing RPC argument: ${name}`);
    }
    return value as number;
  }

  private async handle(method: string, args: Record<string, Object>): Promise<Object> {
    if (accessibilityProvider.instance() === undefined) {
      throw new Error('Accessibility service not enabled. Please enable it in Settings > Accessibility.');
    }
    if (method === 'capture') {
      const snapshot = await this.tree.captureSnapshot();
      const wrapper: Record<string, Object> = {};
      wrapper['snapshot'] = snapshot as Object;
      return wrapper as Object;
    }
    if (method === 'click') {
      await this.tree.clickNode(this.requireArg(args, 'nodeId'));
    } else if (method === 'longClick') {
      await this.tree.longClickNode(this.requireArg(args, 'nodeId'));
    } else if (method === 'performAction') {
      await this.tree.performNamedAction(
        this.requireArg(args, 'nodeId'),
        this.requireArg(args, 'action'),
      );
    } else if (method === 'setText') {
      const updated = await this.tree.setText(this.requireArg(args, 'nodeId'), this.requireArg(args, 'text'));
      const result: Record<string, Object> = {};
      result['text'] = updated;
      return result as Object;
    } else if (method === 'scrollNode') {
      await this.tree.scrollNode(this.requireArg(args, 'nodeId'), this.requireArg(args, 'direction'));
    } else if (method === 'tap') {
      await this.tree.tap(this.requireNumberArg(args, 'x'), this.requireNumberArg(args, 'y'));
    } else if (method === 'swipe') {
      await this.tree.swipe(
        this.requireNumberArg(args, 'x1'),
        this.requireNumberArg(args, 'y1'),
        this.requireNumberArg(args, 'x2'),
        this.requireNumberArg(args, 'y2'),
        this.requireNumberArg(args, 'duration'),
      );
    } else if (method === 'gesture') {
      const pathsValue = args['paths'];
      if (!Array.isArray(pathsValue)) {
        throw new Error('Missing RPC argument: paths');
      }
      await this.tree.customGesture(pathsValue as Array<GesturePathData>);
    } else if (method === 'globalAction') {
      await this.tree.globalAction(this.requireArg(args, 'action'));
    } else {
      throw new Error(`Unknown accessibility RPC method: ${method}`);
    }
    const done: Record<string, Object> = {};
    done['done'] = true;
    return done as Object;
  }

  private messageOf(error: Object): string {
    if (error instanceof Error) {
      return error.message;
    }
    return String(error);
  }
}
