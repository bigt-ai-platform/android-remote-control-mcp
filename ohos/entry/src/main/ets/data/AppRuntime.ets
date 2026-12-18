import { common, Want } from '@kit.AbilityKit';
import { defaultServerConfig, ServerConfig } from './ServerConfig';

export interface SharedTextItem {
  kind: string;
  text: string;
}

export interface SharedFileItem {
  name: string;
  mimeType: string;
  size: number;
  uri: string;
  textContent?: string;
  base64?: string;
}

export interface SharedFileRecord {
  token: string;
  name: string;
  mimeType: string;
  size: number;
  data: ArrayBuffer;
  expiresAt: number;
}

export interface IdempotencyRecord {
  fingerprint: string;
  resultJson: string;
  createdAt: number;
}

export class AppRuntime {
  context?: common.UIAbilityContext;
  config: ServerConfig = defaultServerConfig();
  tunnelUrl: string = '';
  sharedItems: Array<SharedTextItem | SharedFileItem> = [];
  sharedFiles: Map<string, SharedFileRecord> = new Map<string, SharedFileRecord>();
  idempotency: Map<string, IdempotencyRecord> = new Map<string, IdempotencyRecord>();

  setContext(context: common.UIAbilityContext): void {
    this.context = context;
  }

  requireContext(): common.UIAbilityContext {
    if (this.context === undefined) {
      throw new Error('Application context is not available');
    }
    return this.context;
  }

  captureSharedWant(want: Want): void {
    const action = want.action ?? '';
    if (action.includes('sendData') || action.includes('send')) {
      const uri = want.uri;
      if (uri !== undefined && uri.length > 0) {
        const name = uri.substring(uri.lastIndexOf('/') + 1);
        const lower = name.toLowerCase();
        let mime = 'application/octet-stream';
        if (lower.endsWith('.txt') || lower.endsWith('.json') || lower.endsWith('.md')) {
          mime = 'text/plain';
        } else if (lower.endsWith('.jpg') || lower.endsWith('.jpeg')) {
          mime = 'image/jpeg';
        } else if (lower.endsWith('.png')) {
          mime = 'image/png';
        } else if (lower.endsWith('.pdf')) {
          mime = 'application/pdf';
        }
        this.sharedItems.push({ name, mimeType: mime, size: 0, uri });
      }
      const params = want.parameters;
      if (params !== undefined) {
        const textValues = ['ability.params.stream', 'ohos.extra.param.key.content', 'text', 'content'];
        for (let i = 0; i < textValues.length; i++) {
          const value = params[textValues[i]];
          if (typeof value === 'string' && value.length > 0) {
            this.sharedItems.push({ kind: 'text', text: value as string });
            break;
          }
        }
      }
    }
  }

  rememberIdempotency(key: string, fingerprint: string, resultJson: string): void {
    const cutoff = Date.now() - 24 * 60 * 60 * 1000;
    this.idempotency.forEach((record: IdempotencyRecord, mapKey: string) => {
      if (record.createdAt < cutoff) {
        this.idempotency.delete(mapKey);
      }
    });
    if (this.idempotency.size > 4096) {
      this.idempotency.clear();
    }
    this.idempotency.set(key, { fingerprint, resultJson, createdAt: Date.now() });
  }
}

export const appRuntime: AppRuntime = new AppRuntime();
