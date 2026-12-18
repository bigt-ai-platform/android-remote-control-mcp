import { abilityAccessCtrl, common, PermissionRequestResult, Permissions, Want, wantAgent } from '@kit.AbilityKit';
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { fileIo } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import {
  AppSnapshot,
  CallToolResult,
  EmptyCapabilities,
  ErrorMessageResponse,
  HealthResponse,
  InitializeResult,
  JsonRpcError,
  JsonRpcErrorResponse,
  JsonRpcResultResponse,
  ParsedHttpRequest,
  ParsedHttpResponse,
  ServerInfo,
  ToolsListResult,
} from '../data/Models';
import { APP_VERSION, parseServerConfig, ServerConfig } from '../data/ServerConfig';
import { SettingsStore } from '../data/SettingsStore';
import { appRuntime } from '../data/AppRuntime';
import { McpTools } from '../mcp/McpTools';
import { HttpServer, HttpServerOptions } from '../server/HttpServer';
import { generateSelfSignedCertificate } from '../services/CertificateService';
import { baseUrlFromRequest, jsonResponse, splitPath } from '../server/HttpUtils';
import { oauthService, OAuthClientView, PendingApprovalView } from '../server/OAuthService';
import { PairedDeviceView, pairingService, PairingCodeView } from '../server/PairingService';
import { tunnelService, TunnelStatusView } from '../services/TunnelService';

const DEFAULT_BIND_HOST = '0.0.0.0';
const LOG_FILE = 'server_log.json';
const MAX_LOGS = 500;

interface CertificatePair {
  certificatePem: string;
  privateKeyPem: string;
}

class AppControllerImpl {
  private context?: common.UIAbilityContext;
  private settingsStore = new SettingsStore();
  private config: ServerConfig = parseServerConfig('');
  private running = false;
  private status = 'Stopped';
  private server?: HttpServer;
  private backgroundTaskActive: boolean = false;
  private logs: Array<string> = [];
  private logPath = '';
  private readonly tools = new McpTools();
  private readonly listeners: Array<() => void> = [];

  async init(context: common.UIAbilityContext): Promise<void> {
    this.context = context;
    appRuntime.setContext(context);
    this.logPath = `${context.filesDir}/${LOG_FILE}`;
    this.loadLogs();
    this.config = await this.settingsStore.loadConfig(context);
    appRuntime.config = this.config;
    await oauthService.init(context, (message: string) => {
      this.log(message);
      this.notify();
    });
    await pairingService.init(context, (message: string) => {
      this.log(message);
      this.notify();
    });
    tunnelService.init((message: string) => {
      this.log(message);
      this.notify();
    }, `${context.cacheDir}/cloudflared.log`);
    this.log('Controller initialized');
    this.notify();
  }

  private loadLogs(): void {
    try {
      if (fileIo.accessSync(this.logPath)) {
        const parsed = JSON.parse(fileIo.readTextSync(this.logPath)) as Object;
        if (Array.isArray(parsed)) {
          const list = parsed as Array<Object>;
          for (let i = 0; i < list.length; i++) {
            if (typeof list[i] === 'string') {
              this.logs.push(list[i] as string);
            }
          }
        }
      }
    } catch (error) {
      this.logs = [];
    }
  }

  private persistLogs(): void {
    if (this.logPath.length === 0) {
      return;
    }
    try {
      const file = fileIo.openSync(this.logPath,
        fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
      try {
        fileIo.writeSync(file.fd, JSON.stringify(this.logs));
      } finally {
        fileIo.closeSync(file);
      }
    } catch (error) {
      // Log persistence is best-effort.
    }
  }

  snapshot(): AppSnapshot {
    return {
      running: this.running,
      status: this.status,
      host: this.bindHost(),
      port: this.config.port,
      token: this.config.bearerToken,
      logs: this.logs.slice(),
      config: this.config,
    };
  }

  subscribe(listener: () => void): void {
    this.listeners.push(listener);
  }

  unsubscribe(listener: () => void): void {
    const index = this.listeners.indexOf(listener);
    if (index >= 0) {
      this.listeners.splice(index, 1);
    }
  }

  async openAccessibilitySettings(): Promise<void> {
    if (this.context === undefined) {
      return;
    }
    try {
      const want: Want = {
        bundleName: 'com.huawei.hmos.settings',
        abilityName: 'com.huawei.hmos.settings.MainAbility',
        uri: 'accessibility_feature',
      };
      await this.context.startAbility(want);
    } catch (error) {
      this.log(`Unable to open Accessibility settings: ${this.messageOf(error as Object)}`);
      this.notify();
    }
  }

  async requestPermissions(): Promise<void> {
    if (this.context === undefined) {
      return;
    }
    const permissions: Array<Permissions> = [
      'ohos.permission.READ_CALENDAR',
      'ohos.permission.WRITE_CALENDAR',
      'ohos.permission.CAMERA',
      'ohos.permission.MICROPHONE',
      'ohos.permission.LOCATION',
      'ohos.permission.APPROXIMATELY_LOCATION',
      'ohos.permission.CUSTOM_SCREEN_CAPTURE',
      'ohos.permission.READ_WRITE_DOWNLOAD_DIRECTORY',
    ];
    try {
      const atManager = abilityAccessCtrl.createAtManager();
      const result: PermissionRequestResult = await atManager.requestPermissionsFromUser(this.context, permissions);
      this.log(`Permission request completed (${result.authResults.length} results)`);
    } catch (error) {
      this.log(`Permission request failed: ${this.messageOf(error as Object)}`);
    }
    this.notify();
  }

  async updateConfig(config: ServerConfig): Promise<void> {
    if (config.bearerToken.trim().length === 0) {
      config.bearerToken = util.generateRandomUUID(true);
    }
    this.config = config;
    appRuntime.config = config;
    if (this.context !== undefined) {
      await this.settingsStore.saveConfig(this.context, config);
    }
    this.log('Settings saved');
    if (this.running) {
      await this.restart();
    }
    this.notify();
  }

  async regenerateToken(): Promise<void> {
    const next = parseServerConfig(JSON.stringify(this.config));
    next.bearerToken = util.generateRandomUUID(true);
    await this.updateConfig(next);
  }

  clearLogs(): void {
    this.logs = [];
    this.persistLogs();
    this.notify();
  }

  toolNames(): Array<string> {
    return this.tools.allNames().sort();
  }

  tunnelStatus(): TunnelStatusView {
    return tunnelService.status();
  }

  pairingCode(): PairingCodeView | undefined {
    return pairingService.currentCode();
  }

  pairedDevices(): Array<PairedDeviceView> {
    return pairingService.pairedDevices();
  }

  issuePairingCode(): void {
    pairingService.issueCode();
    this.notify();
  }

  async revokePairedDevice(id: string): Promise<void> {
    await pairingService.revokeDevice(id);
    this.notify();
  }

  async revokeAllPairedDevices(): Promise<void> {
    await pairingService.revokeAll();
    this.notify();
  }

  pendingApprovals(): Array<PendingApprovalView> {
    return oauthService.pendingApprovals();
  }

  oauthClients(): Array<OAuthClientView> {
    return oauthService.clientsView();
  }

  async approvePending(id: string): Promise<void> {
    if (oauthService.approvePending(id)) {
      this.notify();
    }
  }

  async denyPending(id: string): Promise<void> {
    if (oauthService.denyPending(id)) {
      this.notify();
    }
  }

  async revokeClient(clientId: string): Promise<void> {
    await oauthService.revokeClient(clientId);
    this.notify();
  }

  private bindHost(): string {
    if (this.config.bindingAddress === 'localhost') {
      return '127.0.0.1';
    }
    if (this.config.bindingAddress === 'specific') {
      const specific = this.config.specificBindAddress.trim();
      return specific.length > 0 ? specific : DEFAULT_BIND_HOST;
    }
    return DEFAULT_BIND_HOST;
  }

  private toolPrefix(): string {
    const slug = this.config.deviceSlug.trim().toLowerCase().replace(/[^a-z0-9]/g, '');
    return slug.length > 0 ? `android_${slug}_` : 'android_';
  }

  async start(): Promise<void> {
    if (this.running) {
      return;
    }
    try {
      this.status = 'Starting';
      this.notify();
      let options: HttpServerOptions = {
        https: false,
        certificatePem: '',
        privateKeyPem: '',
        log: (message: string) => {
          this.log(message);
          this.notify();
        },
      };
      if (this.config.httpsEnabled) {
        const certificate = await this.resolveCertificate();
        options = {
          https: true,
          certificatePem: certificate.certificatePem,
          privateKeyPem: certificate.privateKeyPem,
          log: (message: string) => {
            this.log(message);
            this.notify();
          },
        };
      }
      const host = this.bindHost();
      this.server = new HttpServer(host, this.config.port, async (request: ParsedHttpRequest) => {
        return this.handleRequest(request);
      }, options);
      await this.server.start();
      await this.startBackgroundTask();
      pairingService.maybeIssueForServerStart(this.config);
      this.running = true;
      this.status = 'Running';
      this.log(`Server started on ${host}:${this.config.port} (${this.config.httpsEnabled ? 'HTTPS' : 'HTTP'})`);
      await tunnelService.start(this.config);
      this.notify();
    } catch (error) {
      this.running = false;
      this.status = `Error: ${this.messageOf(error)}`;
      this.server = undefined;
      this.log(this.status);
    }
    this.notify();
  }

  private async resolveCertificate(): Promise<CertificatePair> {
    if (this.config.certificateSource === 'custom') {
      if (this.config.certificatePem.trim().length === 0 || this.config.privateKeyPem.trim().length === 0) {
        throw new Error('Custom HTTPS certificate requires both a certificate PEM and a private key PEM');
      }
      return {
        certificatePem: this.config.certificatePem,
        privateKeyPem: this.config.privateKeyPem,
      };
    }
    if (this.context === undefined) {
      throw new Error('Application context is unavailable');
    }
    const certPath = `${this.context.filesDir}/auto_cert.pem`;
    const keyPath = `${this.context.filesDir}/auto_key.pem`;
    const hostPath = `${this.context.filesDir}/auto_cert_host.txt`;
    try {
      if (fileIo.accessSync(certPath) && fileIo.accessSync(keyPath) && fileIo.accessSync(hostPath)) {
        const cachedHost = fileIo.readTextSync(hostPath).trim();
        if (cachedHost === this.config.certificateHostname) {
          const cached: CertificatePair = {
            certificatePem: fileIo.readTextSync(certPath),
            privateKeyPem: fileIo.readTextSync(keyPath),
          };
          return cached;
        }
      }
    } catch (error) {
      // Regenerate the certificate below.
    }
    const generated = await generateSelfSignedCertificate(this.config.certificateHostname.trim().length > 0
      ? this.config.certificateHostname.trim()
      : 'android-mcp.local');
    try {
      this.writeText(certPath, generated.certificatePem);
      this.writeText(keyPath, generated.privateKeyPem);
      this.writeText(hostPath, this.config.certificateHostname.trim().length > 0
        ? this.config.certificateHostname.trim()
        : 'android-mcp.local');
    } catch (error) {
      // The certificate still works for this run if caching fails.
    }
    return generated;
  }

  private writeText(path: string, content: string): void {
    const file = fileIo.openSync(path, fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
    try {
      fileIo.writeSync(file.fd, content);
    } finally {
      fileIo.closeSync(file);
    }
  }

  async restart(): Promise<void> {
    if (this.running || this.server !== undefined) {
      await this.stop();
    }
    await this.start();
  }

  async stop(): Promise<void> {
    if (!this.running && this.server === undefined) {
      return;
    }
    this.status = 'Stopping';
    this.notify();
    try {
      await this.server?.stop();
    } catch (error) {
      this.log(`Stop error: ${this.messageOf(error)}`);
    }
    this.server = undefined;
    this.running = false;
    this.status = 'Stopped';
    await tunnelService.stop();
    pairingService.clearCode();
    await this.stopBackgroundTask();
    this.log('Server stopped');
    this.notify();
  }

  private async startBackgroundTask(): Promise<void> {
    if (this.context === undefined || this.backgroundTaskActive) {
      return;
    }
    try {
      const want: Want = {
        bundleName: 'com.danielealbano.androidremotecontrolmcp',
        abilityName: 'EntryAbility',
      };
      const info: wantAgent.WantAgentInfo = {
        wants: [want],
        operationType: wantAgent.OperationType.START_ABILITY,
        requestCode: 0,
        wantAgentFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG],
      };
      const agent = await wantAgent.getWantAgent(info);
      await backgroundTaskManager.startBackgroundRunning(
        this.context,
        backgroundTaskManager.BackgroundMode.DATA_TRANSFER,
        agent,
      );
      this.backgroundTaskActive = true;
    } catch (error) {
      this.log(`Background task unavailable: ${JSON.stringify(error)}`);
    }
  }

  private async stopBackgroundTask(): Promise<void> {
    if (!this.backgroundTaskActive || this.context === undefined) {
      return;
    }
    try {
      await backgroundTaskManager.stopBackgroundRunning(this.context);
    } catch (error) {
      this.log(`Background task stop failed: ${this.messageOf(error as Object)}`);
    }
    this.backgroundTaskActive = false;
  }

  private async handleRequest(request: ParsedHttpRequest): Promise<ParsedHttpResponse> {
    const split = splitPath(request.path);
    const path = split.path;
    if (request.method === 'OPTIONS') {
      return {
        status: 204,
        reason: 'No Content',
        contentType: 'text/plain',
        body: '',
      };
    }
    if (path === '/health' && request.method === 'GET') {
      const health: HealthResponse = { status: 'healthy', version: APP_VERSION };
      return jsonResponse(200, 'OK', health as Object);
    }
    if (path.startsWith('/s/') && request.method === 'GET') {
      const token = path.substring(3);
      const record = appRuntime.sharedFiles.get(token);
      if (record === undefined || record.expiresAt <= Date.now()) {
        const notFoundShare: ErrorMessageResponse = { error: 'not_found' };
        return jsonResponse(404, 'Not Found', notFoundShare as Object);
      }
      return {
        status: 200,
        reason: 'OK',
        contentType: record.mimeType,
        body: '',
        binaryBody: record.data,
      };
    }
    const oauthResponse = await oauthService.handle(request, this.config);
    if (oauthResponse !== undefined) {
      return oauthResponse;
    }
    const pairingResponse = pairingService.handleClaim(request, this.config);
    if (pairingResponse !== undefined) {
      return pairingResponse;
    }
    if (path.startsWith('/.well-known/') || path === '/register' || path === '/authorize' ||
      path === '/authorize/status' || path === '/token') {
      const notFound: ErrorMessageResponse = { error: 'not_found' };
      return jsonResponse(404, 'Not Found', notFound as Object);
    }
    if (path !== '/mcp') {
      const notFound: ErrorMessageResponse = { error: 'not_found' };
      return jsonResponse(404, 'Not Found', notFound as Object);
    }
    if (request.method !== 'POST') {
      const methodNotAllowed: ErrorMessageResponse = { error: 'method_not_allowed' };
      const response = jsonResponse(405, 'Method Not Allowed', methodNotAllowed as Object);
      response.allow = 'POST';
      return response;
    }
    const authFailure = this.checkAuthorization(request);
    if (authFailure !== undefined) {
      this.log(`Authorization failed: ${authFailure}`);
      const unauthorized: ErrorMessageResponse = { error: 'unauthorized', message: 'Authentication required' };
      const response = jsonResponse(401, 'Unauthorized', unauthorized as Object);
      response.extraHeaders = this.config.oauthEnabled
        ? {
          'WWW-Authenticate': `Bearer resource_metadata="${baseUrlFromRequest(request.headers, this.config)}/.well-known/oauth-protected-resource/mcp"`,
        }
        : {};
      return response;
    }
    let parsed: Object;
    try {
      parsed = JSON.parse(request.body) as Object;
    } catch (error) {
      return this.jsonErrorResponse(null, -32700, 'Parse error');
    }
    if (parsed === null || typeof parsed !== 'object' || Array.isArray(parsed)) {
      return this.jsonErrorResponse(null, -32600, 'Invalid Request');
    }
    const rpc = parsed as Record<string, Object>;
    const id = rpc['id'] !== undefined ? rpc['id'] : null;
    const method = rpc['method'];
    if (typeof method !== 'string') {
      return this.jsonErrorResponse(id, -32600, 'Invalid Request');
    }
    if (method === 'notifications/initialized' || method.startsWith('notifications/')) {
      return {
        status: 202,
        reason: 'Accepted',
        contentType: 'application/json',
        body: '',
      };
    }
    if (method === 'initialize') {
      const capabilities: EmptyCapabilities = {};
      const serverInfo: ServerInfo = { name: 'android-remote-control-mcp', version: APP_VERSION };
      const init: InitializeResult = {
        protocolVersion: '2025-03-26',
        capabilities,
        serverInfo,
      };
      return this.jsonResultResponse(id, init as Object);
    }
    if (method === 'tools/list') {
      const prefix = this.toolPrefix();
      const list: ToolsListResult = { tools: this.tools.list(prefix) };
      return this.jsonResultResponse(id, list as Object);
    }
    if (method === 'tools/call') {
      const params = (rpc['params'] ?? {}) as Record<string, Object>;
      const nameValue = params['name'];
      const argumentsValue = params['arguments'];
      if (typeof nameValue !== 'string') {
        return this.jsonErrorResponse(id, -32602, 'Invalid params');
      }
      const prefix = this.toolPrefix();
      if (!nameValue.startsWith(prefix)) {
        return this.jsonErrorResponse(id, -32602, 'Invalid tool name');
      }
      const unPrefixed = nameValue.substring(prefix.length);
      if (!this.tools.allNames().includes(unPrefixed)) {
        return this.jsonErrorResponse(id, -32602, 'Unknown tool');
      }
      const args = (argumentsValue === undefined || argumentsValue === null)
        ? {} as Record<string, Object>
        : argumentsValue as Record<string, Object>;
      const start = Date.now();
      let result: CallToolResult;
      try {
        result = await this.tools.call(unPrefixed, args);
      } catch (error) {
        result = { content: [{ type: 'text', text: this.messageOf(error) }], isError: true };
      }
      this.log(`Tool ${unPrefixed} completed in ${Date.now() - start}ms${result.isError === true ? ' (failed)' : ''}`);
      this.notify();
      return this.jsonResultResponse(id, result as Object);
    }
    if (method === 'ping') {
      const empty: EmptyCapabilities = {};
      return this.jsonResultResponse(id, empty as Object);
    }
    return this.jsonErrorResponse(id, -32601, `Method not found: ${method}`);
  }

  private checkAuthorization(request: ParsedHttpRequest): string | undefined {
    if (!this.config.bearerTokenEnabled && !this.config.oauthEnabled) {
      return undefined;
    }
    const header = request.headers['authorization'];
    if (header === undefined) {
      return 'missing Authorization header';
    }
    const trimmed = header.trim();
    const prefix = 'Bearer ';
    if (trimmed.length <= prefix.length || trimmed.substring(0, prefix.length).toLowerCase() !== 'bearer ') {
      return 'malformed Authorization header';
    }
    const provided = trimmed.substring(prefix.length).trim();
    if (this.config.bearerTokenEnabled &&
      this.config.bearerToken.length > 0 &&
      provided.length === this.config.bearerToken.length &&
      this.constantTimeEquals(provided, this.config.bearerToken)) {
      return undefined;
    }
    if (pairingService.validateToken(provided)) {
      return undefined;
    }
    if (this.config.oauthEnabled) {
      const baseUrl = baseUrlFromRequest(request.headers, this.config);
      if (oauthService.validateAccessToken(provided, baseUrl)) {
        return undefined;
      }
    }
    if (this.config.bearerTokenEnabled && this.config.bearerToken.length === 0) {
      return 'bearer token is empty (closed until a token is set or bearer is disabled)';
    }
    return 'invalid token';
  }

  private jsonResultResponse(id: Object | null, result: Object): ParsedHttpResponse {
    const response: JsonRpcResultResponse = { jsonrpc: '2.0', id, result };
    return jsonResponse(200, 'OK', response as Object);
  }

  private jsonErrorResponse(id: Object | null, code: number, message: string): ParsedHttpResponse {
    const error: JsonRpcError = { code, message };
    const response: JsonRpcErrorResponse = { jsonrpc: '2.0', id, error };
    return jsonResponse(200, 'OK', response as Object);
  }

  private constantTimeEquals(a: string, b: string): boolean {
    let diff = a.length ^ b.length;
    for (let i = 0; i < a.length; i++) {
      diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
    }
    return diff === 0;
  }

  log(message: string): void {
    const now = new Date();
    const line = `[${now.toTimeString().substring(0, 8)}] ${message}`;
    this.logs.push(line);
    while (this.logs.length > MAX_LOGS) {
      this.logs.shift();
    }
    this.persistLogs();
  }

  private notify(): void {
    for (const listener of this.listeners) {
      listener();
    }
  }

  private messageOf(error: Object): string {
    if (error instanceof Error) {
      return error.message;
    }
    return String(error);
  }
}

const controller: AppControllerImpl = new AppControllerImpl();

export function getAppController(): AppControllerImpl {
  return controller;
}
