import { common } from '@kit.AbilityKit';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { fileIo } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { ParsedHttpRequest, ParsedHttpResponse } from '../data/Models';
import { ServerConfig } from '../data/ServerConfig';
import { jsonResponse } from './HttpUtils';

const PAIRING_FILE = 'paired_devices.json';
const CODE_TTL_MS = 10 * 60 * 1000;
const CODE_ALPHABET = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
const MAX_ATTEMPTS = 20;
const WINDOW_MS = 60 * 1000;
const MAX_BODY_BYTES = 4096;
const NAME_MAX = 64;

export interface PairingCodeView {
  code: string;
  expiresAtMs: number;
}

export interface PairedDevice {
  id: string;
  name: string | null;
  tokenSha256: string;
  createdAtMs: number;
  lastUsedAtMs: number;
}

export interface PairedDeviceView {
  id: string;
  name: string | null;
  createdAtMs: number;
  lastUsedAtMs: number;
}

class PairingWindow {
  startMs: number;
  count: number;

  constructor(startMs: number, count: number) {
    this.startMs = startMs;
    this.count = count;
  }
}

interface PairClaimRequest {
  code?: string;
  name?: string;
}

interface PairClaimResponse {
  token: string;
  device_id: string;
  name?: string;
}

interface PairErrorBody {
  error: string;
  message: string;
}

function normalizeCode(input: string): string {
  return input.toUpperCase().replace(/[^A-Z0-9]/g, '');
}

function base64UrlEncode(bytes: Uint8Array): string {
  return new util.Base64Helper().encodeToStringSync(bytes, util.Type.BASIC_URL_SAFE);
}

function sha256Hex(text: string): string {
  const md = cryptoFramework.createMd('SHA256');
  md.updateSync({ data: new util.TextEncoder().encodeInto(text) });
  const digest = md.digestSync().data;
  let hex = '';
  for (let i = 0; i < digest.length; i++) {
    const part = digest[i].toString(16);
    hex += part.length === 1 ? `0${part}` : part;
  }
  return hex;
}

function randomCode(): string {
  const bytes = cryptoFramework.createRandom().generateRandomSync(8).data;
  let code = '';
  for (let i = 0; i < 8; i++) {
    code += CODE_ALPHABET.charAt(bytes[i] % CODE_ALPHABET.length);
  }
  return code;
}

function randomToken(): string {
  const bytes = cryptoFramework.createRandom().generateRandomSync(32).data;
  return base64UrlEncode(bytes);
}

function constantTimeEquals(a: string, b: string): boolean {
  let diff = a.length ^ b.length;
  for (let i = 0; i < a.length; i++) {
    diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  }
  return diff === 0;
}

function claimerKey(headers: Record<string, string>): string {
  const cf = headers['cf-connecting-ip'];
  if (cf !== undefined && cf.trim().length > 0) {
    return cf.trim();
  }
  const forwarded = headers['x-forwarded-for'];
  if (forwarded !== undefined && forwarded.trim().length > 0) {
    const parts = forwarded.split(',');
    return parts[parts.length - 1].trim();
  }
  return 'peer';
}

export class PairingService {
  private context?: common.UIAbilityContext;
  private log: (message: string) => void = () => {};
  private dataPath = '';
  private code: PairingCodeView | undefined = undefined;
  private readonly devices: Array<PairedDevice> = [];
  private readonly attempts: Map<string, PairingWindow> = new Map<string, PairingWindow>();
  private lastPersist = 0;

  async init(context: common.UIAbilityContext, log: (message: string) => void): Promise<void> {
    this.context = context;
    this.log = log;
    this.dataPath = `${context.filesDir}/${PAIRING_FILE}`;
    try {
      if (fileIo.accessSync(this.dataPath)) {
        const parsed = JSON.parse(fileIo.readTextSync(this.dataPath)) as Object;
        if (Array.isArray(parsed)) {
          const list = parsed as Array<Object>;
          for (let i = 0; i < list.length; i++) {
            const item = list[i] as Record<string, Object>;
            const id = item['id'];
            const tokenSha256 = item['tokenSha256'];
            if (typeof id !== 'string' || typeof tokenSha256 !== 'string') continue;
            const nameValue = item['name'];
            this.devices.push({
              id: id as string,
              name: typeof nameValue === 'string' ? nameValue as string : null,
              tokenSha256: tokenSha256 as string,
              createdAtMs: typeof item['createdAtMs'] === 'number' ? item['createdAtMs'] as number : Date.now(),
              lastUsedAtMs: typeof item['lastUsedAtMs'] === 'number' ? item['lastUsedAtMs'] as number : Date.now(),
            });
          }
        }
      }
    } catch (error) {
      this.devices.splice(0, this.devices.length);
    }
  }

  private async persist(): Promise<void> {
    if (this.dataPath.length === 0) return;
    try {
      const file = fileIo.openSync(this.dataPath,
        fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
      try {
        fileIo.writeSync(file.fd, JSON.stringify(this.devices));
      } finally {
        fileIo.closeSync(file);
      }
      this.lastPersist = Date.now();
    } catch (error) {
      this.log(`Paired devices could not be saved: ${error instanceof Error ? error.message : String(error)}`);
    }
  }

  currentCode(): PairingCodeView | undefined {
    if (this.code === undefined) return undefined;
    if (this.code.expiresAtMs <= Date.now()) {
      this.code = undefined;
      return undefined;
    }
    return this.code;
  }

  issueCode(): PairingCodeView {
    const issued: PairingCodeView = {
      code: randomCode(),
      expiresAtMs: Date.now() + CODE_TTL_MS,
    };
    this.code = issued;
    return issued;
  }

  maybeIssueForServerStart(config: ServerConfig): void {
    if ((config.bearerTokenEnabled || config.oauthEnabled) && this.currentCode() === undefined) {
      this.issueCode();
    }
  }

  clearCode(): void {
    this.code = undefined;
  }

  pairedDevices(): Array<PairedDeviceView> {
    const result: Array<PairedDeviceView> = [];
    for (let i = 0; i < this.devices.length; i++) {
      const d = this.devices[i];
      result.push({
        id: d.id,
        name: d.name,
        createdAtMs: d.createdAtMs,
        lastUsedAtMs: d.lastUsedAtMs,
      });
    }
    return result;
  }

  async revokeDevice(id: string): Promise<void> {
    const before = this.devices.length;
    for (let i = this.devices.length - 1; i >= 0; i--) {
      if (this.devices[i].id === id) {
        this.devices.splice(i, 1);
      }
    }
    if (this.devices.length !== before) {
      await this.persist();
      this.log('Paired device revoked');
    }
  }

  async revokeAll(): Promise<void> {
    if (this.devices.length === 0) return;
    this.devices.splice(0, this.devices.length);
    await this.persist();
    this.log('All paired devices revoked');
  }

  validateToken(token: string): boolean {
    if (token.length === 0 || this.devices.length === 0) return false;
    const hash = sha256Hex(token);
    for (let i = 0; i < this.devices.length; i++) {
      if (constantTimeEquals(this.devices[i].tokenSha256, hash)) {
        this.devices[i].lastUsedAtMs = Date.now();
        if (Date.now() - this.lastPersist > 60000) {
          this.persist();
        }
        return true;
      }
    }
    return false;
  }

  private allowAttempt(key: string): boolean {
    const now = Date.now();
    this.attempts.forEach((window: PairingWindow, mapKey: string) => {
      if (now - window.startMs >= WINDOW_MS) {
        this.attempts.delete(mapKey);
      }
    });
    const current = this.attempts.get(key);
    if (current !== undefined && current.count >= MAX_ATTEMPTS) {
      return false;
    }
    if (current === undefined) {
      this.attempts.set(key, new PairingWindow(now, 1));
    } else {
      current.count += 1;
    }
    return true;
  }

  handleClaim(request: ParsedHttpRequest, config: ServerConfig): ParsedHttpResponse | undefined {
    if (request.path.split('?')[0] !== '/pair/claim') {
      return undefined;
    }
    if (request.method !== 'POST') {
      const error: PairErrorBody = { error: 'method_not_allowed', message: 'method not allowed' };
      const response = jsonResponse(405, 'Method Not Allowed', error);
      response.allow = 'POST';
      return response;
    }
    if (!config.bearerTokenEnabled && !config.oauthEnabled) {
      const error: PairErrorBody = { error: 'not_found', message: 'pairing is disabled on an open server' };
      return jsonResponse(404, 'Not Found', error);
    }
    const key = claimerKey(request.headers);
    if (!this.allowAttempt(key)) {
      const error: PairErrorBody = { error: 'rate_limited', message: 'too many attempts' };
      return jsonResponse(429, 'Too Many Requests', error);
    }
    const bodyLength = new util.TextEncoder().encodeInto(request.body).byteLength;
    if (bodyLength > MAX_BODY_BYTES) {
      const error: PairErrorBody = { error: 'invalid_request', message: 'body too large' };
      return jsonResponse(413, 'Payload Too Large', error);
    }
    let parsed: Object;
    try {
      parsed = JSON.parse(request.body) as Object;
    } catch (error) {
      const body: PairErrorBody = { error: 'invalid_request', message: 'body must be JSON' };
      return jsonResponse(400, 'Bad Request', body);
    }
    if (parsed === null || typeof parsed !== 'object' || Array.isArray(parsed)) {
      const body: PairErrorBody = { error: 'invalid_request', message: 'body must be an object' };
      return jsonResponse(400, 'Bad Request', body);
    }
    const req = parsed as PairClaimRequest;
    const code = typeof req.code === 'string' ? req.code.trim() : '';
    if (code.length === 0) {
      const body: PairErrorBody = { error: 'invalid_request', message: 'code required' };
      return jsonResponse(400, 'Bad Request', body);
    }
    const active = this.currentCode();
    if (active === undefined || !constantTimeEquals(normalizeCode(code), normalizeCode(active.code))) {
      this.log(`Pairing claim failed from ${key}`);
      const body: PairErrorBody = { error: 'invalid_code', message: 'invalid or expired pairing code' };
      return jsonResponse(404, 'Not Found', body);
    }
    this.code = undefined;
    let name: string | null = null;
    if (typeof req.name === 'string') {
      const trimmed = req.name.trim().substring(0, NAME_MAX);
      if (trimmed.length > 0) name = trimmed;
    }
    const token = randomToken();
    const now = Date.now();
    const device: PairedDevice = {
      id: util.generateRandomUUID(true),
      name,
      tokenSha256: sha256Hex(token),
      createdAtMs: now,
      lastUsedAtMs: now,
    };
    this.devices.push(device);
    this.persist();
    this.log(`Device paired: ${name !== null ? name : device.id}`);
    const responseBody: PairClaimResponse = {
      token,
      device_id: device.id,
    };
    if (name !== null) responseBody.name = name;
    return jsonResponse(200, 'OK', responseBody);
  }
}

export const pairingService: PairingService = new PairingService();
