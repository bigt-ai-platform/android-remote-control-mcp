import { webSocket } from '@kit.NetworkKit';
import { http } from '@kit.NetworkKit';
import { util } from '@kit.ArkTS';
import { appRuntime } from '../data/AppRuntime';
import { ServerConfig } from '../data/ServerConfig';
import nativeTunnels from 'libtunnels.so';

const TUNNELMOLE_ENDPOINT = 'wss://service.tunnelmole.com:8083';
const TUNNELMOLE_VERSION = '2.4.4';
const BACKOFF_MS: Array<number> = [1000, 2000, 4000, 8000, 16000];
const HOP_BY_HOP: Array<string> = [
  'connection', 'keep-alive', 'proxy-authenticate', 'proxy-authorization', 'te', 'trailer',
  'transfer-encoding', 'upgrade', 'content-length', 'host', 'accept-encoding',
];

export interface TunnelEndpoint {
  url: string;
  valid: boolean;
}

export interface TunnelStatusView {
  state: string;
  provider: string;
  endpoints: Array<TunnelEndpoint>;
  message: string;
}

interface ConnectionInfoMessage {
  isCli: boolean;
  isNpm: boolean;
  nodeVersion: string;
  tunnelmoleVersion: string;
}

interface InitialiseMessage {
  type: string;
  clientId: string;
  connectionInfo: ConnectionInfoMessage;
}

interface ForwardedRequest {
  type: string;
  requestId: string;
  url: string;
  method: string;
  headers: Record<string, Object>;
  body: string;
}

interface ForwardedResponse {
  type: string;
  requestId: string;
  url: string;
  statusCode: number;
  headers: Record<string, string>;
  body: string;
}

function randomClientId(): string {
  return util.generateRandomUUID(true).replace(/-/g, '');
}

function mapMethod(method: string): http.RequestMethod | undefined {
  const upper = method.toUpperCase();
  if (upper === 'GET') return http.RequestMethod.GET;
  if (upper === 'POST') return http.RequestMethod.POST;
  if (upper === 'PUT') return http.RequestMethod.PUT;
  if (upper === 'DELETE') return http.RequestMethod.DELETE;
  if (upper === 'PATCH') return http.RequestMethod.PATCH;
  if (upper === 'HEAD') return http.RequestMethod.HEAD;
  if (upper === 'OPTIONS') return http.RequestMethod.OPTIONS;
  return undefined;
}

function decodeBase64(base64: string): ArrayBuffer {
  if (base64.length === 0) {
    return new ArrayBuffer(0);
  }
  const decoded = new util.Base64Helper().decodeSync(base64, util.Type.BASIC);
  const copy = new Uint8Array(decoded.length);
  copy.set(decoded);
  return copy.buffer;
}

function encodeBase64(data: ArrayBuffer): string {
  if (data.byteLength === 0) {
    return '';
  }
  return new util.Base64Helper().encodeToStringSync(new Uint8Array(data), util.Type.BASIC);
}

function stringHeaderValue(value: Object): string {
  if (typeof value === 'string') {
    return value as string;
  }
  if (Array.isArray(value)) {
    const list = value as Array<Object>;
    const parts: Array<string> = [];
    for (let i = 0; i < list.length; i++) {
      if (typeof list[i] === 'string') {
        parts.push(list[i] as string);
      }
    }
    return parts.join(', ');
  }
  return String(value);
}

class TunnelRunner {
  private stopped = true;
  private config?: ServerConfig;
  private ws?: webSocket.WebSocket;
  private clientId = '';
  private hostname = '';
  private backoffIndex = 0;
  private reconnectTimer: number = -1;
  private generation = 0;
  private state = 'disconnected';
  private endpoints: Array<TunnelEndpoint> = [];
  private message = '';
  private provider = '';

  private readonly log: (message: string) => void;

  constructor(log: (message: string) => void) {
    this.log = log;
  }

  status(): TunnelStatusView {
    return {
      state: this.state,
      provider: this.provider,
      endpoints: this.endpoints.slice(),
      message: this.message,
    };
  }

  async start(config: ServerConfig): Promise<void> {
    await this.stopInternal(false);
    this.config = config;
    this.provider = config.tunnelProvider;
    this.hostname = '';
    this.backoffIndex = 0;
    this.endpoints = [];
    this.message = '';
    appRuntime.tunnelUrl = '';
    if (!config.tunnelEnabled) {
      this.state = 'disconnected';
      return;
    }
    if (config.tunnelProvider !== 'tunnelmole') {
      this.state = 'error';
      this.message = 'The selected tunnel provider is not available on HarmonyOS. Select Tunnelmole (public HTTPS tunnel).';
      this.log(`Tunnel error: ${this.message}`);
      return;
    }
    this.stopped = false;
    this.clientId = randomClientId();
    this.generation += 1;
    await this.connectAttempt(this.generation);
  }

  async stop(): Promise<void> {
    await this.stopInternal(true);
  }

  private async stopInternal(updateState: boolean): Promise<void> {
    this.stopped = true;
    this.generation += 1;
    if (this.reconnectTimer >= 0) {
      clearTimeout(this.reconnectTimer);
      this.reconnectTimer = -1;
    }
    if (this.ws !== undefined) {
      const socket = this.ws;
      this.ws = undefined;
      try {
        await socket.close();
      } catch (error) {
        // Socket already closed.
      }
    }
    appRuntime.tunnelUrl = '';
    if (updateState) {
      const wasActive = this.state === 'connected' || this.state === 'connecting' || this.state === 'error';
      this.state = 'disconnected';
      this.endpoints = [];
      this.message = '';
      if (wasActive) {
        this.log('Tunnel stopped');
      }
    }
  }

  private async connectAttempt(generation: number): Promise<void> {
    if (this.stopped || generation !== this.generation || this.config === undefined) {
      return;
    }
    this.state = 'connecting';
    this.message = '';
    this.endpoints = [];
    appRuntime.tunnelUrl = '';
    this.log(`Tunnel connecting (${this.provider})...`);
    const socket = webSocket.createWebSocket();
    this.ws = socket;
    let opened = false;
    let failedHandled = false;

    socket.on('open', () => {
      opened = true;
      if (this.stopped || generation !== this.generation) {
        return;
      }
      const info: ConnectionInfoMessage = {
        isCli: false,
        isNpm: false,
        nodeVersion: '22.0.0',
        tunnelmoleVersion: TUNNELMOLE_VERSION,
      };
      const message: InitialiseMessage = {
        type: 'initialise',
        clientId: this.clientId,
        connectionInfo: info,
      };
      this.sendJson(socket, message);
    });

    socket.on('message', (error: Object, value: string | ArrayBuffer) => {
      if (error !== undefined && error !== null) {
        return;
      }
      if (this.stopped || generation !== this.generation) {
        return;
      }
      let text: string;
      if (typeof value === 'string') {
        text = value as string;
      } else {
        text = util.TextDecoder.create('utf-8').decodeToString(new Uint8Array(value as ArrayBuffer));
      }
      this.handleMessage(socket, generation, text);
    });

    socket.on('close', () => {
      if (!opened && failedHandled) {
        return;
      }
      this.handleDisconnect(generation, 'Tunnel connection closed');
    });

    socket.on('error', (error: Object) => {
      if (failedHandled) {
        return;
      }
      failedHandled = true;
      this.handleDisconnect(generation, `Tunnel connection failed: ${this.errorText(error)}`);
    });

    try {
      await socket.connect(TUNNELMOLE_ENDPOINT);
    } catch (error) {
      this.handleDisconnect(generation, `Tunnel connection failed: ${this.errorText(error as Object)}`);
    }
  }

  private sendJson(socket: webSocket.WebSocket, value: Object): void {
    socket.send(JSON.stringify(value)).catch((error: Object) => {
      this.log(`Tunnel send failed: ${this.errorText(error)}`);
    });
  }

  private sendJsonSafe(socket: webSocket.WebSocket, value: Object): void {
    socket.send(JSON.stringify(value)).catch((error: Object) => {
      this.log(`Tunnel response send failed: ${this.errorText(error)}`);
    });
  }

  private handleDisconnect(generation: number, reason: string): void {
    if (this.stopped || generation !== this.generation) {
      return;
    }
    this.state = 'error';
    this.message = reason;
    this.endpoints = [];
    appRuntime.tunnelUrl = '';
    this.log(reason);
    if (this.ws !== undefined) {
      const socket = this.ws;
      this.ws = undefined;
      socket.close().catch(() => {});
    }
    this.scheduleReconnect(generation);
  }

  private scheduleReconnect(generation: number): void {
    if (this.stopped || generation !== this.generation || this.reconnectTimer >= 0) {
      return;
    }
    const delay = BACKOFF_MS[Math.min(this.backoffIndex, BACKOFF_MS.length - 1)];
    this.backoffIndex = Math.min(this.backoffIndex + 1, BACKOFF_MS.length - 1);
    this.reconnectTimer = setTimeout(() => {
      this.reconnectTimer = -1;
      this.connectAttempt(generation);
    }, delay);
  }

  private handleMessage(socket: webSocket.WebSocket, generation: number, text: string): void {
    let parsed: Object;
    try {
      parsed = JSON.parse(text) as Object;
    } catch (error) {
      return;
    }
    if (parsed === null || typeof parsed !== 'object' || Array.isArray(parsed)) {
      return;
    }
    const message = parsed as Record<string, Object>;
    const type = message['type'];
    if (typeof type !== 'string') {
      return;
    }
    if (type === 'hostnameAssigned') {
      const hostname = message['hostname'];
      if (typeof hostname !== 'string' || (hostname as string).length === 0) {
        return;
      }
      this.hostname = hostname as string;
      const url = `https://${this.hostname}`;
      this.state = 'connected';
      this.message = '';
      this.endpoints = [{ url, valid: true }];
      this.backoffIndex = 0;
      appRuntime.tunnelUrl = url;
      this.log(`Tunnel connected: ${url}`);
      return;
    }
    if (type === 'forwardedRequest') {
      this.forwardRequest(socket, generation, message as Object as ForwardedRequest);
      return;
    }
    if (type === 'hostnameAlreadyTaken') {
      this.log('Tunnel hostname is already taken');
      return;
    }
    if (type === 'invalidSubscription') {
      this.log('Tunnelmole subscription invalid; continuing with a free random hostname');
      return;
    }
    if (type === 'clientMessage') {
      const msg = message['message'];
      if (typeof msg === 'string') {
        this.log(`Tunnel: ${(msg as string).substring(0, 300)}`);
      }
      return;
    }
    if (type === 'clientDisconnect') {
      this.handleDisconnect(generation, 'Tunnel service asked the client to disconnect');
    }
  }

  private forwardRequest(socket: webSocket.WebSocket, generation: number, request: ForwardedRequest): void {
    this.forwardToLocal(request).then((response: ForwardedResponse) => {
      if (!this.stopped && generation === this.generation) {
        this.sendJsonSafe(socket, response);
      }
    }).catch((error: Object) => {
      if (!this.stopped && generation === this.generation) {
        this.sendJsonSafe(socket, this.errorResponse(request, 502,
          'Tunnelmole could not get a response from the local service. Check that the service is running and listening on the expected port.'));
      }
      this.log(`Tunnel forward failed: ${this.errorText(error)}`);
    });
  }

  private errorResponse(request: ForwardedRequest, statusCode: number, text: string): ForwardedResponse {
    const headers: Record<string, string> = {};
    headers['content-type'] = 'text/plain; charset=utf-8';
    return {
      type: 'forwardedResponse',
      requestId: typeof request.requestId === 'string' ? request.requestId : '',
      url: typeof request.url === 'string' ? request.url : '/',
      statusCode,
      headers,
      body: new util.Base64Helper().encodeToStringSync(new util.TextEncoder().encodeInto(text), util.Type.BASIC),
    };
  }

  private async forwardToLocal(request: ForwardedRequest): Promise<ForwardedResponse> {
    const config = this.config;
    if (config === undefined) {
      return this.errorResponse(request, 502, 'Tunnel is not configured');
    }
    const requestId = typeof request.requestId === 'string' ? request.requestId : '';
    const urlPath = typeof request.url === 'string' && request.url.startsWith('/') ? request.url : '/';
    const method = typeof request.method === 'string' ? request.method : 'GET';
    const localMethod = mapMethod(method);
    if (localMethod === undefined) {
      return this.errorResponse(request, 400, 'Unsupported method');
    }
    const scheme = config.httpsEnabled ? 'https' : 'http';
    let host = '127.0.0.1';
    if (config.bindingAddress === 'specific' && config.specificBindAddress.trim().length > 0) {
      host = config.specificBindAddress.trim();
    }
    const localUrl = `${scheme}://${host}:${config.port}${urlPath}`;
    const headers: Record<string, string> = {};
    if (request.headers !== undefined && request.headers !== null) {
      const keys = Object.keys(request.headers);
      for (let i = 0; i < keys.length; i++) {
        const lower = keys[i].toLowerCase();
        if (HOP_BY_HOP.includes(lower)) {
          continue;
        }
        headers[lower] = stringHeaderValue(request.headers[keys[i]]);
      }
    }
    if (this.hostname.length > 0) {
      headers['x-forwarded-host'] = this.hostname;
      headers['x-forwarded-proto'] = 'https';
    }
    const options: http.HttpRequestOptions = {
      method: localMethod,
      header: headers,
      expectDataType: http.HttpDataType.ARRAY_BUFFER,
      connectTimeout: 10000,
      readTimeout: 120000,
      usingCache: false,
      maxRedirects: 0,
      usingProxy: false,
      remoteValidation: scheme === 'https' ? 'skip' : 'system',
    };
    const bodyText = typeof request.body === 'string' ? request.body : '';
    if (bodyText.length > 0) {
      options.body = decodeBase64(bodyText);
    }
    const client = http.createHttp();
    try {
      const response = await client.request(localUrl, options);
      const responseHeaders: Record<string, string> = {};
      if (response.header !== undefined && response.header !== null) {
        const source = response.header as Record<string, Object>;
        const keys = Object.keys(source);
        for (let i = 0; i < keys.length; i++) {
          const lower = keys[i].toLowerCase();
          if (HOP_BY_HOP.includes(lower) || lower === 'content-encoding') {
            continue;
          }
          responseHeaders[lower] = stringHeaderValue(source[keys[i]]);
        }
      }
      if (responseHeaders['content-type'] === undefined) {
        responseHeaders['content-type'] = 'application/octet-stream';
      }
      let resultBuffer = new ArrayBuffer(0);
      if (response.result instanceof ArrayBuffer) {
        resultBuffer = response.result as ArrayBuffer;
      } else if (typeof response.result === 'string') {
        const bytes = new util.TextEncoder().encodeInto(response.result as string);
        const copy = new Uint8Array(bytes.length);
        copy.set(bytes);
        resultBuffer = copy.buffer as ArrayBuffer;
      }
      const forwarded: ForwardedResponse = {
        type: 'forwardedResponse',
        requestId,
        url: urlPath,
        statusCode: typeof response.responseCode === 'number' ? response.responseCode : 502,
        headers: responseHeaders,
        body: encodeBase64(resultBuffer),
      };
      return forwarded;
    } finally {
      client.destroy();
    }
  }

  private errorText(error: Object): string {
    if (error instanceof Error) {
      return error.message;
    }
    if (error !== null && typeof error === 'object') {
      const record = error as Record<string, Object>;
      const message = record['message'];
      const code = record['code'];
      if (typeof message === 'string') {
        return typeof code === 'number' ? `${message} (${code})` : message;
      }
    }
    return String(error);
  }
}

interface NativeTunnelEndpoint {
  url?: string;
  valid?: boolean;
}

interface NativeTunnelStatusJson {
  state?: string;
  provider?: string;
  endpoints?: Array<NativeTunnelEndpoint>;
  message?: string;
}

function parseNativeStatus(raw: string): TunnelStatusView {
  let parsed: Object;
  try {
    parsed = JSON.parse(raw) as Object;
  } catch (error) {
    return { state: 'error', provider: '', endpoints: [], message: 'Invalid tunnel status' };
  }
  if (parsed === null || typeof parsed !== 'object' || Array.isArray(parsed)) {
    return { state: 'error', provider: '', endpoints: [], message: 'Invalid tunnel status' };
  }
  const record = parsed as NativeTunnelStatusJson;
  const endpoints: Array<TunnelEndpoint> = [];
  const list = record.endpoints ?? [];
  for (let i = 0; i < list.length; i++) {
    const url = typeof list[i].url === 'string' ? list[i].url as string : '';
    if (url.length > 0) {
      endpoints.push({ url, valid: list[i].valid !== false });
    }
  }
  return {
    state: typeof record.state === 'string' ? record.state as string : 'disconnected',
    provider: typeof record.provider === 'string' ? record.provider as string : '',
    endpoints,
    message: typeof record.message === 'string' ? record.message as string : '',
  };
}

export class TunnelService {
  private log: (message: string) => void = () => {};
  private runner: TunnelRunner = new TunnelRunner((message: string) => {
    this.log(message);
  });
  private currentConfig?: ServerConfig;
  private logFile = '';
  private mode = 'none';
  private nativeActive = false;
  private nativeTimer: number = -1;
  private nativeStatus: TunnelStatusView = { state: 'disconnected', provider: '', endpoints: [], message: '' };
  private lastLoggedTunnelUrl = '';
  private lastLoggedTunnelError = '';
  private lastLoggedEndpointCount = -1;

  init(log: (message: string) => void, logFile: string): void {
    this.log = log;
    this.logFile = logFile;
    try {
      nativeTunnels.redirectLog(`${logFile}.go.log`);
    } catch (error) {
      // Log redirection is diagnostic only.
    }
    this.runner = new TunnelRunner((message: string) => {
      this.log(message);
    });
  }

  async start(config: ServerConfig): Promise<void> {
    await this.stop();
    this.currentConfig = config;
    this.lastLoggedTunnelUrl = '';
    this.lastLoggedTunnelError = '';
    this.lastLoggedEndpointCount = -1;
    if (!config.tunnelEnabled) {
      this.mode = 'none';
      this.nativeStatus = { state: 'disconnected', provider: '', endpoints: [], message: '' };
      return;
    }
    if (config.tunnelProvider === 'tunnelmole') {
      this.mode = 'tunnelmole';
      await this.runner.start(config);
      return;
    }
    if (config.tunnelProvider === 'cloudflare' || config.tunnelProvider === 'ngrok') {
      this.mode = 'native';
      this.startNative(config);
      return;
    }
    this.mode = 'none';
    this.nativeStatus = {
      state: 'error',
      provider: config.tunnelProvider,
      endpoints: [],
      message: 'Arc tunnel requires Android hardware attestation and is not available on HarmonyOS. Select tunnelmole, cloudflare or ngrok.',
    };
    this.log(`Tunnel error: ${this.nativeStatus.message}`);
  }

  private localServerUrl(config: ServerConfig): string {
    const scheme = config.httpsEnabled ? 'https' : 'http';
    let host = '127.0.0.1';
    if (config.bindingAddress === 'specific' && config.specificBindAddress.trim().length > 0) {
      host = config.specificBindAddress.trim();
    }
    return `${scheme}://${host}:${config.port}`;
  }

  private startNative(config: ServerConfig): void {
    const provider = config.tunnelProvider;
    const localUrl = this.localServerUrl(config);
    let arg1 = '';
    let arg2 = '';
    if (provider === 'cloudflare') {
      arg1 = config.cloudflareTunnelMode === 'token' ? 'token' : 'free';
      arg2 = config.cloudflareTunnelToken.trim();
    } else {
      arg1 = config.ngrokAuthtoken.trim();
      arg2 = config.ngrokDomain.trim();
    }
    this.nativeStatus = { state: 'connecting', provider, endpoints: [], message: '' };
    this.nativeActive = true;
    appRuntime.tunnelUrl = '';
    try {
      nativeTunnels.startTunnel(provider, localUrl, arg1, arg2, this.logFile);
    } catch (error) {
      this.nativeActive = false;
      const message = error instanceof Error ? error.message : String(error);
      this.nativeStatus = { state: 'error', provider, endpoints: [], message };
      this.log(`Tunnel error: ${message}`);
      return;
    }
    this.log(`Tunnel connecting (${provider})...`);
    this.nativeTimer = setInterval(() => {
      this.pollNative();
    }, 350);
    this.pollNative();
  }

  private pollNative(): void {
    if (!this.nativeActive) {
      return;
    }
    let raw = '';
    try {
      raw = nativeTunnels.getStatus();
    } catch (error) {
      const message = error instanceof Error ? error.message : String(error);
      this.nativeStatus = {
        state: 'error',
        provider: this.nativeStatus.provider,
        endpoints: [],
        message,
      };
      appRuntime.tunnelUrl = '';
      this.log(`Tunnel error: ${message}`);
      return;
    }
    const parsed = parseNativeStatus(raw);
    const previousState = this.nativeStatus.state;
    const previousMessage = this.nativeStatus.message;
    this.nativeStatus = parsed;
    let firstUrl = '';
    if (parsed.state === 'connected') {
      firstUrl = parsed.endpoints.length > 0 ? parsed.endpoints[0].url : '';
      appRuntime.tunnelUrl = firstUrl;
      if (firstUrl.length > 0 && firstUrl !== this.lastLoggedTunnelUrl) {
        this.lastLoggedTunnelUrl = firstUrl;
        this.log(`Tunnel connected: ${firstUrl}`);
      } else if (parsed.endpoints.length > 0 && parsed.endpoints.length !== this.lastLoggedEndpointCount) {
        this.lastLoggedEndpointCount = parsed.endpoints.length;
        for (let i = 0; i < parsed.endpoints.length; i++) {
          if (parsed.endpoints[i].valid !== false) {
            appRuntime.tunnelUrl = parsed.endpoints[i].url;
            if (appRuntime.tunnelUrl !== this.lastLoggedTunnelUrl) {
              this.lastLoggedTunnelUrl = appRuntime.tunnelUrl;
              this.log(`Tunnel connected: ${appRuntime.tunnelUrl}`);
            }
            break;
          }
        }
      } else if (firstUrl.length === 0 && previousState !== 'connected') {
        this.log(`Tunnel connected (${parsed.provider})`);
      }
      this.lastLoggedTunnelError = '';
    } else if (parsed.state === 'error') {
      appRuntime.tunnelUrl = '';
      if (parsed.message.length > 0 && parsed.message !== this.lastLoggedTunnelError) {
        this.lastLoggedTunnelError = parsed.message;
        this.log(`Tunnel error: ${parsed.message}`);
      }
    } else if (parsed.state === 'disconnected' && previousState !== 'disconnected') {
      appRuntime.tunnelUrl = '';
      if (previousMessage.length > 0 && previousMessage !== parsed.message) {
        // State changes are logged by the provider itself.
      }
    }
    if (parsed.state === 'connected' && firstUrl.length > 0) {
      this.lastLoggedTunnelError = '';
    }
  }

  async stop(): Promise<void> {
    if (this.nativeTimer >= 0) {
      clearInterval(this.nativeTimer);
      this.nativeTimer = -1;
    }
    const wasNative = this.nativeActive;
    if (this.nativeActive) {
      this.nativeActive = false;
      try {
        nativeTunnels.stopTunnel();
      } catch (error) {
        // Native library not loaded or already stopped.
      }
      appRuntime.tunnelUrl = '';
      this.nativeStatus = {
        state: 'disconnected',
        provider: this.nativeStatus.provider,
        endpoints: [],
        message: '',
      };
      if (wasNative) {
        this.log('Tunnel stopped');
      }
    }
    if (this.mode === 'tunnelmole') {
      await this.runner.stop();
    }
    this.mode = 'none';
  }

  status(): TunnelStatusView {
    if (this.mode === 'tunnelmole') {
      return this.runner.status();
    }
    if (this.mode === 'native') {
      return this.nativeStatus;
    }
    return this.nativeStatus;
  }
}

export const tunnelService: TunnelService = new TunnelService();
