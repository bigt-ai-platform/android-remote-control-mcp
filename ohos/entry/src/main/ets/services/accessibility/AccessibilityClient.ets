import { socket } from '@kit.NetworkKit';
import { util } from '@kit.ArkTS';
import {
  ACCESSIBILITY_NOT_ENABLED,
  ACCESSIBILITY_RPC_PORT,
  GesturePathData,
  RpcRequest,
  RpcResponse,
  ScreenSnapshot,
} from './AccessibilityModels';

export class AccessibilityClient {
  private requestCounter: number = 0;
  private readonly decoder = util.TextDecoder.create('utf-8');

  async capture(): Promise<ScreenSnapshot> {
    const result = await this.call('capture', {});
    const snapshot = result['snapshot'];
    if (snapshot === undefined || snapshot === null) {
      throw new Error('Accessibility service returned an empty snapshot');
    }
    return snapshot as ScreenSnapshot;
  }

  async click(nodeId: string): Promise<void> {
    const args: Record<string, Object> = {};
    args['nodeId'] = nodeId;
    await this.call('click', args);
  }

  async longClick(nodeId: string): Promise<void> {
    const args: Record<string, Object> = {};
    args['nodeId'] = nodeId;
    await this.call('longClick', args);
  }

  async performAction(nodeId: string, action: string): Promise<void> {
    const args: Record<string, Object> = {};
    args['nodeId'] = nodeId;
    args['action'] = action;
    await this.call('performAction', args);
  }

  async setText(nodeId: string, text: string): Promise<string> {
    const args: Record<string, Object> = {};
    args['nodeId'] = nodeId;
    args['text'] = text;
    const result = await this.call('setText', args);
    const updated = result['text'];
    return typeof updated === 'string' ? updated : text;
  }

  async scrollNode(nodeId: string, direction: string): Promise<void> {
    const args: Record<string, Object> = {};
    args['nodeId'] = nodeId;
    args['direction'] = direction;
    await this.call('scrollNode', args);
  }

  async tap(x: number, y: number): Promise<void> {
    const args: Record<string, Object> = {};
    args['x'] = x;
    args['y'] = y;
    await this.call('tap', args);
  }

  async swipe(x1: number, y1: number, x2: number, y2: number, duration: number): Promise<void> {
    const args: Record<string, Object> = {};
    args['x1'] = x1;
    args['y1'] = y1;
    args['x2'] = x2;
    args['y2'] = y2;
    args['duration'] = duration;
    await this.call('swipe', args);
  }

  async customGesture(paths: Array<GesturePathData>): Promise<void> {
    const args: Record<string, Object> = {};
    args['paths'] = paths as Object;
    await this.call('gesture', args);
  }

  async globalAction(action: string): Promise<void> {
    const args: Record<string, Object> = {};
    args['action'] = action;
    await this.call('globalAction', args);
  }

  private async call(method: string, args: Record<string, Object>): Promise<Record<string, Object>> {
    this.requestCounter += 1;
    const request: RpcRequest = { id: this.requestCounter, method, args };
    return await this.sendRequest(JSON.stringify(request) + '\n');
  }

  private sendRequest(payload: string): Promise<Record<string, Object>> {
    return new Promise<Record<string, Object>>((resolve, reject) => {
      const client = socket.constructTCPSocketInstance();
      let settled = false;
      let raw = new Uint8Array(0);
      const timer = setTimeout(() => {
        if (settled) {
          return;
        }
        settled = true;
        client.close().catch(() => {});
        reject(new Error('Accessibility service request timed out'));
      }, 15000);
      const fail = (message: string): void => {
        if (settled) {
          return;
        }
        settled = true;
        clearTimeout(timer);
        client.close().catch(() => {});
        reject(new Error(message));
      };
      const succeed = (value: Record<string, Object>): void => {
        if (settled) {
          return;
        }
        settled = true;
        clearTimeout(timer);
        client.close().catch(() => {});
        resolve(value);
      };
      client.on('message', (info: socket.SocketMessageInfo) => {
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
        try {
          const response = JSON.parse(line) as RpcResponse;
          if (!response.ok) {
            fail(response.error ?? 'Accessibility service request failed');
            return;
          }
          succeed((response.result ?? {}) as Record<string, Object>);
        } catch (error) {
          fail('Accessibility service returned invalid data');
        }
      });
      client.on('error', () => {
        fail(ACCESSIBILITY_NOT_ENABLED);
      });
      client.on('close', () => {
        if (!settled) {
          fail(ACCESSIBILITY_NOT_ENABLED);
        }
      });
      const options: socket.TCPConnectOptions = {
        address: { address: '127.0.0.1', port: ACCESSIBILITY_RPC_PORT, family: 1 },
        timeout: 3000,
      };
      client.connect(options).then(async () => {
        try {
          await client.send({ data: payload, encoding: 'UTF-8' });
        } catch (error) {
          fail('Failed to contact the accessibility service');
        }
      }).catch(() => {
        fail(ACCESSIBILITY_NOT_ENABLED);
      });
    });
  }
}

export const accessibilityClient: AccessibilityClient = new AccessibilityClient();
