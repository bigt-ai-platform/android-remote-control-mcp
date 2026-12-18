import { common } from '@kit.AbilityKit';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { util } from '@kit.ArkTS';
import { http } from '@kit.NetworkKit';
import { fileIo } from '@kit.CoreFileKit';
import { ParsedHttpRequest, ParsedHttpResponse } from '../data/Models';
import { ServerConfig } from '../data/ServerConfig';
import {
  baseUrlFromRequest,
  htmlEscape,
  htmlResponse,
  jsonResponse,
  parseForm,
  parseQuery,
  parseUrl,
  splitPath,
  SplitPath,
  textResponse,
  urlDecode,
} from './HttpUtils';

const OAUTH_DATA_FILE = 'oauth_data.json';
const ACCESS_TTL_SECONDS = 86400;
const REFRESH_TTL_SECONDS = 7776000;
const AUTH_CODE_TTL_MS = 60000;
const APPROVAL_WINDOW_MS = 300000;
const MAX_CLIENTS = 20;
const MAX_CONNECTIONS_PER_CLIENT = 10;
const MAX_PENDING_APPROVALS = 10;
const MAX_METADATA_BYTES = 5120;

const DOMAIN_CLAUDE = 'claude.ai';
const DOMAIN_CHATGPT = 'chatgpt.com';
const DOMAIN_KIMI = 'kimi.com';
const DOCUMENT_DOMAINS: Array<string> = [DOMAIN_CLAUDE, DOMAIN_CHATGPT, DOMAIN_KIMI];
const EXACT_REDIRECTS: Array<string> = [
  'https://claude.ai/api/mcp/auth_callback',
  'https://chatgpt.com/connector_platform_oauth_redirect',
  'https://www.kimi.com/mcp-oauth-callback',
];

export interface OAuthConnection {
  connectionId: string;
  refreshJti: string;
  createdAt: number;
  lastUsedAt: number;
}

export interface OAuthClientRecord {
  clientId: string;
  clientName: string;
  redirectUris: Array<string>;
  isCimd: boolean;
  connections: Array<OAuthConnection>;
  createdAt: number;
  authorized: boolean;
  revoked: boolean;
}

interface OAuthDataFile {
  secret: string;
  clients: Array<OAuthClientRecord>;
}

export interface PendingApprovalView {
  id: string;
  code: string;
  clientName: string;
  clientId: string;
  redirectHost: string;
  isLoopback: boolean;
  expiresAt: number;
}

export interface OAuthClientView {
  clientId: string;
  clientName: string;
  isCimd: boolean;
  redirectHost: string;
  connections: number;
  createdAt: number;
  authorized: boolean;
}

interface PendingApproval {
  id: string;
  code: string;
  clientId: string;
  clientName: string;
  redirectUri: string;
  state: string;
  codeChallenge: string;
  resource: string;
  scope: string;
  isCimd: boolean;
  expiresAt: number;
  status: string;
  redirectUrl: string;
  redirectHost: string;
  isLoopback: boolean;
}

interface AuthCodeRecord {
  code: string;
  clientId: string;
  clientName: string;
  redirectUri: string;
  codeChallenge: string;
  scope: string;
  resource: string;
  isCimd: boolean;
  expiresAt: number;
}

interface CimdDocument {
  clientName: string;
  redirectUris: Array<string>;
}


interface ProtectedResourceMetadata {
  resource: string;
  authorization_servers: Array<string>;
  bearer_methods_supported: Array<string>;
  resource_name: string;
}

interface AuthorizationServerMetadata {
  issuer: string;
  authorization_endpoint: string;
  token_endpoint: string;
  registration_endpoint: string;
  response_types_supported: Array<string>;
  grant_types_supported: Array<string>;
  code_challenge_methods_supported: Array<string>;
  token_endpoint_auth_methods_supported: Array<string>;
  scopes_supported: Array<string>;
  client_id_metadata_document_supported: boolean;
  authorization_response_iss_parameter_supported: boolean;
}

interface RegisteredClientBody {
  client_id: string;
  client_name: string;
  redirect_uris: Array<string>;
  grant_types: Array<string>;
  response_types: Array<string>;
  token_endpoint_auth_method: string;
  client_id_issued_at: number;
}

interface AuthorizeStatusBody {
  status: string;
  redirect_url?: string;
}

interface JwtPayload {
  iss: string;
  sub: string;
  aud: string;
  client_id: string;
  connection_id: string;
  typ: string;
  iat: number;
  exp: number;
  jti: string;
}

interface TokenResponseBody {
  access_token: string;
  token_type: string;
  expires_in: number;
  refresh_token: string;
  scope: string;
}

interface OAuthErrorBody {
  error: string;
  error_description?: string;
}

interface MethodNotAllowedBody {
  error: string;
}

interface UnknownStatusBody {
  status: string;
}

type LogFunction = (message: string) => void;

function base64UrlEncode(bytes: Uint8Array): string {
  return new util.Base64Helper().encodeToStringSync(bytes, util.Type.BASIC_URL_SAFE);
}

function base64UrlDecode(text: string): Uint8Array {
  const padding = (4 - (text.length % 4)) % 4;
  const padded = text + '='.repeat(padding);
  return new util.Base64Helper().decodeSync(padded, util.Type.BASIC_URL_SAFE);
}

function utf8(text: string): Uint8Array {
  return new util.TextEncoder().encodeInto(text);
}

function utf8Decode(bytes: Uint8Array): string {
  return util.TextDecoder.create('utf-8').decodeToString(bytes);
}

function hmacSha256(keyBytes: Uint8Array, data: Uint8Array): Uint8Array {
  const generator = cryptoFramework.createSymKeyGenerator('HMAC');
  const symKey = generator.convertKeySync({ data: keyBytes });
  const mac = cryptoFramework.createMac('SHA256');
  mac.initSync(symKey);
  mac.updateSync({ data });
  return mac.doFinalSync().data;
}

function sha256(bytes: Uint8Array): Uint8Array {
  const md = cryptoFramework.createMd('SHA256');
  md.updateSync({ data: bytes });
  return md.digestSync().data;
}

function randomBytes(length: number): Uint8Array {
  return cryptoFramework.createRandom().generateRandomSync(length).data;
}

function randomToken(length: number = 32): string {
  return base64UrlEncode(randomBytes(length));
}

function constantTimeEquals(a: string, b: string): boolean {
  let diff = a.length ^ b.length;
  for (let i = 0; i < a.length; i++) {
    diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  }
  return diff === 0;
}

function isLoopbackHost(host: string): boolean {
  return host === 'localhost' || host === '127.0.0.1' || host === '[::1]';
}

function isLoopbackRedirect(uri: string): boolean {
  const parts = parseUrl(uri);
  return parts !== undefined && parts.scheme === 'http' && isLoopbackHost(parts.host);
}

function isAllowedRedirectUri(uri: string): boolean {
  if (EXACT_REDIRECTS.includes(uri)) {
    return true;
  }
  if (/^https:\/\/chatgpt\.com\/connector\/oauth\/[A-Za-z0-9_-]+$/.test(uri)) {
    return true;
  }
  if (/^https:\/\/oauth-redirect(?:-sandbox|-test)?\.googleusercontent\.com\/[ra]\/user_bound_custom-mcp-[0-9a-f]{24}$/.test(uri)) {
    return true;
  }
  return isLoopbackRedirect(uri);
}

function redirectMatches(registered: string, requested: string): boolean {
  if (registered === requested) {
    return true;
  }
  if (isLoopbackRedirect(registered) && isLoopbackRedirect(requested)) {
    const a = parseUrl(registered);
    const b = parseUrl(requested);
    return a !== undefined && b !== undefined && a.host === b.host;
  }
  return false;
}

function domainOfHost(host: string): string {
  const lower = host.toLowerCase();
  for (let i = 0; i < DOCUMENT_DOMAINS.length; i++) {
    const domain = DOCUMENT_DOMAINS[i];
    if (lower === domain || lower.endsWith(`.${domain}`)) {
      return domain;
    }
  }
  return '';
}

function metadataDocumentUrlValid(clientId: string): boolean {
  if (!clientId.startsWith('https://')) {
    return false;
  }
  const parts = parseUrl(clientId);
  if (parts === undefined) {
    return false;
  }
  if (parts.scheme !== 'https' || parts.hasUserInfo || parts.port.length > 0) {
    return false;
  }
  if (parts.host !== parts.host.toLowerCase() || parts.host.endsWith('.')) {
    return false;
  }
  if (domainOfHost(parts.host).length === 0) {
    return false;
  }
  if (parts.path === '/' || parts.path.length <= 1) {
    return false;
  }
  if (parts.query.length > 0 || parts.fragment.length > 0) {
    return false;
  }
  if (parts.path.includes('%') || parts.rawAuthority.includes('%')) {
    return false;
  }
  const segments = parts.path.split('/');
  for (let i = 0; i < segments.length; i++) {
    if (segments[i] === '.' || segments[i] === '..' || segments[i] === '') {
      if (i !== 0) {
        return false;
      }
    }
  }
  return true;
}

function noStoreHeaders(): Record<string, string> {
  const headers: Record<string, string> = {};
  headers['Cache-Control'] = 'no-store';
  return headers;
}

function escapeJsonForScript(value: string): string {
  return value.split('\\').join('\\\\').split('"').join('\\"').split('\n').join('\\n').split('\r').join('\\r');
}

export class OAuthService {
  private context?: common.UIAbilityContext;
  private log: LogFunction = () => {};
  private secret: string = '';
  private clients: Array<OAuthClientRecord> = [];
  private pending: Array<PendingApproval> = [];
  private authCodes: Array<AuthCodeRecord> = [];
  private dataPath = '';
  private lastPersist = 0;

  async init(context: common.UIAbilityContext, log: LogFunction): Promise<void> {
    this.context = context;
    this.log = log;
    this.dataPath = `${context.filesDir}/${OAUTH_DATA_FILE}`;
    let raw = '';
    try {
      if (fileIo.accessSync(this.dataPath)) {
        raw = fileIo.readTextSync(this.dataPath);
      }
    } catch (error) {
      raw = '';
    }
    if (raw.length > 0) {
      try {
        const parsed = JSON.parse(raw) as OAuthDataFile;
        if (typeof parsed.secret === 'string' && parsed.secret.length > 0) {
          this.secret = parsed.secret;
        }
        if (Array.isArray(parsed.clients)) {
          this.clients = parsed.clients;
        }
      } catch (error) {
        this.log('OAuth data file was corrupt and has been reset');
      }
    }
    if (this.secret.length === 0) {
      this.secret = randomToken(32);
      await this.persist();
    }
  }

  private async persist(): Promise<void> {
    if (this.dataPath.length === 0) {
      return;
    }
    const data: OAuthDataFile = { secret: this.secret, clients: this.clients };
    try {
      const file = fileIo.openSync(this.dataPath,
        fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
      try {
        fileIo.writeSync(file.fd, JSON.stringify(data));
      } finally {
        fileIo.closeSync(file);
      }
      this.lastPersist = Date.now();
    } catch (error) {
      this.log(`OAuth data could not be saved: ${error instanceof Error ? error.message : String(error)}`);
    }
  }

  hasAnyClients(): boolean {
    return this.clients.length > 0;
  }

  pendingApprovals(): Array<PendingApprovalView> {
    this.prunePending();
    const views: Array<PendingApprovalView> = [];
    for (let i = 0; i < this.pending.length; i++) {
      const item = this.pending[i];
      if (item.status === 'pending') {
        views.push({
          id: item.id,
          code: item.code,
          clientName: item.clientName,
          clientId: item.clientId,
          redirectHost: item.redirectHost,
          isLoopback: item.isLoopback,
          expiresAt: item.expiresAt,
        });
      }
    }
    return views;
  }

  clientsView(): Array<OAuthClientView> {
    const views: Array<OAuthClientView> = [];
    for (let i = 0; i < this.clients.length; i++) {
      const client = this.clients[i];
      if (client.revoked) {
        continue;
      }
      let redirectHost = '';
      if (client.redirectUris.length > 0) {
        const parts = parseUrl(client.redirectUris[0]);
        redirectHost = parts !== undefined ? parts.host : '';
      }
      if (client.isCimd) {
        const parts = parseUrl(client.clientId);
        redirectHost = parts !== undefined ? parts.host : redirectHost;
      }
      views.push({
        clientId: client.clientId,
        clientName: client.clientName,
        isCimd: client.isCimd,
        redirectHost,
        connections: client.connections.length,
        createdAt: client.createdAt,
        authorized: client.authorized,
      });
    }
    return views;
  }

  approvePending(id: string): boolean {
    this.prunePending();
    for (let i = 0; i < this.pending.length; i++) {
      const item = this.pending[i];
      if (item.id !== id || item.status !== 'pending') {
        continue;
      }
      const code = randomToken(32);
      this.authCodes.push({
        code,
        clientId: item.clientId,
        clientName: item.clientName,
        redirectUri: item.redirectUri,
        codeChallenge: item.codeChallenge,
        scope: item.scope,
        resource: item.resource,
        isCimd: item.isCimd,
        expiresAt: Date.now() + AUTH_CODE_TTL_MS,
      });
      item.status = 'approved';
      item.redirectUrl = this.buildSuccessRedirect(item.redirectUri, code, item.state, item.resource);
      this.log(`OAuth request approved for ${item.clientName}`);
      return true;
    }
    return false;
  }

  denyPending(id: string): boolean {
    this.prunePending();
    for (let i = 0; i < this.pending.length; i++) {
      const item = this.pending[i];
      if (item.id !== id || item.status !== 'pending') {
        continue;
      }
      item.status = 'denied';
      item.redirectUrl = this.buildErrorRedirect(item.redirectUri, 'access_denied', item.state);
      this.log(`OAuth request denied for ${item.clientName}`);
      return true;
    }
    return false;
  }

  async revokeClient(clientId: string): Promise<void> {
    for (let i = 0; i < this.clients.length; i++) {
      if (this.clients[i].clientId === clientId) {
        this.clients[i].revoked = true;
        this.clients[i].connections = [];
      }
    }
    await this.persist();
    this.log('OAuth client revoked');
  }

  private prunePending(): void {
    const now = Date.now();
    const kept: Array<PendingApproval> = [];
    for (let i = 0; i < this.pending.length; i++) {
      const item = this.pending[i];
      if (item.status === 'pending' && item.expiresAt <= now) {
        item.status = 'expired';
        item.redirectUrl = this.buildErrorRedirect(item.redirectUri, 'access_denied', item.state);
      }
      if (item.expiresAt > now - 3600000) {
        kept.push(item);
      }
    }
    this.pending = kept;
    const codes: Array<AuthCodeRecord> = [];
    for (let i = 0; i < this.authCodes.length; i++) {
      if (this.authCodes[i].expiresAt > now) {
        codes.push(this.authCodes[i]);
      }
    }
    this.authCodes = codes;
  }

  private buildSuccessRedirect(redirectUri: string, code: string, state: string, resource: string): string {
    const issuer = this.issuerForResource(resource);
    let url = `${redirectUri}${redirectUri.includes('?') ? '&' : '?'}code=${encodeURIComponent(code)}`;
    if (state.length > 0) {
      url += `&state=${encodeURIComponent(state)}`;
    }
    if (issuer.length > 0) {
      url += `&iss=${encodeURIComponent(issuer)}`;
    }
    return url;
  }

  private buildErrorRedirect(redirectUri: string, error: string, state: string): string {
    let url = `${redirectUri}${redirectUri.includes('?') ? '&' : '?'}error=${encodeURIComponent(error)}`;
    if (state.length > 0) {
      url += `&state=${encodeURIComponent(state)}`;
    }
    return url;
  }

  private issuerForResource(resource: string): string {
    if (resource.endsWith('/mcp')) {
      return resource.substring(0, resource.length - 4);
    }
    return resource;
  }

  async handle(request: ParsedHttpRequest, config: ServerConfig): Promise<ParsedHttpResponse | undefined> {
    if (!config.oauthEnabled) {
      return undefined;
    }
    const split = splitPath(request.path);
    const path = split.path;
    const baseUrl = baseUrlFromRequest(request.headers, config);

    if (request.method === 'GET' && path.startsWith('/.well-known/oauth-protected-resource')) {
      const metadata: ProtectedResourceMetadata = {
        resource: `${baseUrl}/mcp`,
        authorization_servers: [baseUrl],
        bearer_methods_supported: ['header'],
        resource_name: 'MobileMCP',
      };
      return jsonResponse(200, 'OK', metadata);
    }
    if (request.method === 'GET' && (
      path === '/.well-known/oauth-authorization-server' ||
      path.startsWith('/.well-known/oauth-authorization-server/') ||
      path === '/.well-known/openid-configuration' ||
      path.startsWith('/.well-known/openid-configuration/'))) {
      const metadata: AuthorizationServerMetadata = {
        issuer: baseUrl,
        authorization_endpoint: `${baseUrl}/authorize`,
        token_endpoint: `${baseUrl}/token`,
        registration_endpoint: `${baseUrl}/register`,
        response_types_supported: ['code'],
        grant_types_supported: ['authorization_code', 'refresh_token'],
        code_challenge_methods_supported: ['S256'],
        token_endpoint_auth_methods_supported: ['none'],
        scopes_supported: ['mcp'],
        client_id_metadata_document_supported: true,
        authorization_response_iss_parameter_supported: true,
      };
      return jsonResponse(200, 'OK', metadata);
    }
    if (request.method === 'POST' && path === '/register') {
      return this.handleRegister(request, baseUrl);
    }
    if (request.method === 'GET' && path === '/authorize') {
      return this.handleAuthorize(split.query, request.headers, config, baseUrl);
    }
    if (request.method === 'GET' && path === '/authorize/status') {
      return this.handleAuthorizeStatus(parseQuery(split.query));
    }
    if (request.method === 'POST' && path === '/token') {
      return this.handleToken(request, config, baseUrl);
    }
    if (path === '/register' || path === '/authorize' || path === '/authorize/status' || path === '/token') {
      const errorBody: MethodNotAllowedBody = { error: 'method_not_allowed' };
      return jsonResponse(405, 'Method Not Allowed', errorBody);
    }
    return undefined;
  }

  private async handleRegister(request: ParsedHttpRequest, baseUrl: string): Promise<ParsedHttpResponse> {
    let parsed: Object;
    try {
      parsed = JSON.parse(request.body) as Object;
    } catch (error) {
      return this.tokenError(400, 'invalid_client_metadata', 'body must be JSON');
    }
    if (parsed === null || typeof parsed !== 'object' || Array.isArray(parsed)) {
      return this.tokenError(400, 'invalid_client_metadata', 'body must be a JSON object');
    }
    const body = parsed as Record<string, Object>;
    const redirectsRaw = body['redirect_uris'];
    if (!Array.isArray(redirectsRaw)) {
      return this.tokenError(400, 'invalid_redirect_uri', 'redirect_uris is required');
    }
    const redirectsList = redirectsRaw as Array<Object>;
    if (redirectsList.length === 0) {
      return this.tokenError(400, 'invalid_redirect_uri', 'redirect_uris must not be empty');
    }
    const redirects: Array<string> = [];
    for (let i = 0; i < redirectsList.length; i++) {
      if (typeof redirectsList[i] !== 'string' || !isAllowedRedirectUri(redirectsList[i] as string)) {
        return this.tokenError(400, 'invalid_redirect_uri', 'redirect_uri is not allowed');
      }
      redirects.push(redirectsList[i] as string);
    }
    const grantTypes = body['grant_types'];
    if (grantTypes !== undefined) {
      if (!Array.isArray(grantTypes) || !(grantTypes as Array<Object>).includes('authorization_code')) {
        return this.tokenError(400, 'invalid_client_metadata', 'grant_types must include authorization_code');
      }
    }
    const responseTypes = body['response_types'];
    if (responseTypes !== undefined) {
      if (!Array.isArray(responseTypes) || !(responseTypes as Array<Object>).includes('code')) {
        return this.tokenError(400, 'invalid_client_metadata', 'response_types must include code');
      }
    }
    const authMethod = body['token_endpoint_auth_method'];
    if (authMethod !== undefined && authMethod !== 'none') {
      return this.tokenError(400, 'invalid_client_metadata', 'only token_endpoint_auth_method none is supported');
    }
    if (body['client_secret'] !== undefined) {
      return this.tokenError(400, 'invalid_client_metadata', 'client secrets are not supported');
    }
    let clientName = 'MCP client';
    if (body['client_name'] !== undefined) {
      if (typeof body['client_name'] !== 'string' || (body['client_name'] as string).trim().length === 0) {
        return this.tokenError(400, 'invalid_client_metadata', 'client_name must be a non-empty string');
      }
      clientName = (body['client_name'] as string).trim();
    }
    const clientId = util.generateRandomUUID(true);
    const record: OAuthClientRecord = {
      clientId,
      clientName,
      redirectUris: redirects,
      isCimd: false,
      connections: [],
      createdAt: Date.now(),
      authorized: false,
      revoked: false,
    };
    this.clients = this.clients.filter((item: OAuthClientRecord) => !item.revoked);
    while (this.clients.length >= MAX_CLIENTS) {
      let victim = -1;
      for (let i = 0; i < this.clients.length; i++) {
        if (!this.clients[i].authorized) {
          victim = i;
          break;
        }
      }
      if (victim < 0) {
        victim = 0;
        for (let i = 1; i < this.clients.length; i++) {
          if (this.clients[i].createdAt < this.clients[victim].createdAt) {
            victim = i;
          }
        }
      }
      const removed = this.clients[victim];
      this.clients.splice(victim, 1);
      if (removed.authorized) {
        this.log(`OAuth client evicted: ${removed.clientName}`);
      }
    }
    this.clients.push(record);
    await this.persist();
    this.log(`OAuth client registered: ${clientName}`);
    const registered: RegisteredClientBody = {
      client_id: clientId,
      client_name: clientName,
      redirect_uris: redirects,
      grant_types: ['authorization_code', 'refresh_token'],
      response_types: ['code'],
      token_endpoint_auth_method: 'none',
      client_id_issued_at: Math.floor(Date.now() / 1000),
    };
    const response = jsonResponse(201, 'Created', registered);
    response.extraHeaders = noStoreHeaders();
    return response;
  }

  private errorPage(message: string): ParsedHttpResponse {
    const body = `<!DOCTYPE html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">` +
      `<title>MobileMCP - Authorization error</title><style>body{font-family:sans-serif;background:#121212;color:#e8e8e8;padding:24px}` +
      `h1{font-size:22px}p{font-size:16px;line-height:1.4}</style></head><body>` +
      `<h1>Authorization failed</h1><p>${htmlEscape(message)}</p></body></html>`;
    return htmlResponse(400, 'Bad Request', body);
  }

  private async handleAuthorize(
    query: string,
    headers: Record<string, string>,
    config: ServerConfig,
    baseUrl: string,
  ): Promise<ParsedHttpResponse> {
    const params = parseQuery(query);
    const responseType = params['response_type'] ?? '';
    if (responseType !== 'code') {
      return this.errorPage('response_type must be code');
    }
    const clientId = params['client_id'] ?? '';
    if (clientId.length === 0) {
      return this.errorPage('client_id is required');
    }
    const redirectUri = params['redirect_uri'] ?? '';
    if (redirectUri.length === 0 || !isAllowedRedirectUri(redirectUri)) {
      return this.errorPage('redirect_uri is not allowed');
    }
    const codeChallenge = params['code_challenge'] ?? '';
    const method = params['code_challenge_method'] ?? 'S256';
    if (codeChallenge.length === 0 || method !== 'S256') {
      return this.errorPage('PKCE with code_challenge_method S256 is required');
    }
    const canonicalResource = `${baseUrl}/mcp`;
    const resource = params['resource'] ?? canonicalResource;
    if (resource !== canonicalResource) {
      this.log('OAuth authorize refused: resource does not match this server');
      return this.errorPage('invalid_target: resource does not match this server');
    }
    const state = params['state'] ?? '';
    const scope = params['scope'] ?? 'mcp';

    let clientName = '';
    let isCimd = false;
    if (clientId.startsWith('https://')) {
      if (!metadataDocumentUrlValid(clientId)) {
        this.log(`OAuth client metadata document refused (${clientId}): invalid URL`);
        return this.errorPage('client_id metadata document URL is not allowed');
      }
      const document = await this.fetchCimdDocument(clientId);
      if (document === undefined) {
        return this.errorPage('client metadata document could not be loaded');
      }
      let redirectListed = false;
      for (let i = 0; i < document.redirectUris.length; i++) {
        if (redirectMatches(document.redirectUris[i], redirectUri)) {
          redirectListed = true;
          break;
        }
      }
      if (!redirectListed) {
        return this.errorPage('redirect_uri is not listed in the client metadata document');
      }
      const redirectParts = parseUrl(redirectUri);
      const docParts = parseUrl(clientId);
      if (redirectParts !== undefined && docParts !== undefined && !isLoopbackRedirect(redirectUri)) {
        const docDomain = domainOfHost(docParts.host);
        const redirectDomain = domainOfHost(redirectParts.host);
        if (docDomain.length === 0 || docDomain !== redirectDomain) {
          return this.errorPage('redirect_uri domain does not match the client metadata document domain');
        }
      }
      clientName = document.clientName;
      isCimd = true;
    } else {
      const client = this.findClient(clientId);
      if (client === undefined || client.revoked) {
        return this.errorPage('unknown client_id');
      }
      let redirectListed = false;
      for (let i = 0; i < client.redirectUris.length; i++) {
        if (redirectMatches(client.redirectUris[i], redirectUri)) {
          redirectListed = true;
          break;
        }
      }
      if (!redirectListed) {
        return this.errorPage('redirect_uri is not registered for this client');
      }
      clientName = client.clientName;
    }

    this.prunePending();
    while (this.pending.filter((item: PendingApproval) => item.status === 'pending').length >= MAX_PENDING_APPROVALS) {
      let oldestIndex = -1;
      for (let i = 0; i < this.pending.length; i++) {
        if (this.pending[i].status === 'pending' && (oldestIndex < 0 || this.pending[i].expiresAt < this.pending[oldestIndex].expiresAt)) {
          oldestIndex = i;
        }
      }
      if (oldestIndex < 0) {
        break;
      }
      this.pending[oldestIndex].status = 'denied';
    }

    const redirectParts = parseUrl(redirectUri);
    const redirectHost = redirectParts !== undefined ? redirectParts.host : '';
    const loopback = isLoopbackRedirect(redirectUri);
    const codeNumber = 10 + Math.floor(Math.random() * 90);
    const pending: PendingApproval = {
      id: randomToken(16),
      code: `${codeNumber}`,
      clientId,
      clientName,
      redirectUri,
      state,
      codeChallenge,
      resource,
      scope,
      isCimd,
      expiresAt: Date.now() + APPROVAL_WINDOW_MS,
      status: 'pending',
      redirectUrl: '',
      redirectHost,
      isLoopback: loopback,
    };
    this.pending.push(pending);
    this.log(`OAuth authorization requested by ${clientName} (${redirectHost})`);
    return htmlResponse(200, 'OK', this.consentPage(pending));
  }

  private consentPage(pending: PendingApproval): string {
    const loopbackWarning = pending.isLoopback
      ? `<p class="warn">This redirect goes to an app on the computer where this login page is open. Only approve if you started this login yourself.</p>`
      : '';
    return `<!DOCTYPE html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">` +
      `<title>MobileMCP - Authorize ${htmlEscape(pending.clientName)}</title>` +
      `<style>body{font-family:sans-serif;background:#121212;color:#e8e8e8;padding:24px;max-width:560px;margin:auto}` +
      `h1{font-size:22px}.code{font-size:40px;letter-spacing:8px;font-weight:bold;margin:18px 0;color:#8ab4f8}` +
      `.warn{background:#3b2b00;padding:12px;border-radius:8px;color:#ffdf8a}p{font-size:16px;line-height:1.45}` +
      `code{background:#222;padding:2px 6px;border-radius:4px}</style></head><body>` +
      `<h1>Authorize ${htmlEscape(pending.clientName)}</h1>` +
      `<p>Approve this connection in the <strong>MobileMCP</strong> app on the device and confirm the code shown there matches:</p>` +
      `<div class="code">${htmlEscape(pending.code)}</div>` +
      `<p>Redirect host: <code>${htmlEscape(pending.redirectHost)}</code></p>` +
      loopbackWarning +
      `<p id="status">Waiting for approval…</p>` +
      `<script>const id="${escapeJsonForScript(pending.id)}";` +
      `function poll(){fetch('/authorize/status?id='+encodeURIComponent(id)).then(r=>r.json()).then(function(d){` +
      `if(d.status==='approved'||d.status==='denied'||d.status==='expired'){document.getElementById('status').textContent='Redirecting…';if(d.redirect_url){window.location.href=d.redirect_url;}else{document.getElementById('status').textContent='Request '+d.status;}}` +
      `else{setTimeout(poll,1500);}}).catch(function(){setTimeout(poll,2500);});}` +
      `poll();</script></body></html>`;
  }

  private handleAuthorizeStatus(params: Record<string, string>): ParsedHttpResponse {
    const id = params['id'] ?? '';
    this.prunePending();
    for (let i = 0; i < this.pending.length; i++) {
      const item = this.pending[i];
      if (item.id === id) {
        const result: AuthorizeStatusBody = { status: item.status };
        if (item.redirectUrl.length > 0) {
          result.redirect_url = item.redirectUrl;
        }
        const response = jsonResponse(200, 'OK', result);
        response.extraHeaders = noStoreHeaders();
        return response;
      }
    }
    const unknownStatus: UnknownStatusBody = { status: 'unknown' };
    return jsonResponse(404, 'Not Found', unknownStatus);
  }

  private async fetchCimdDocument(clientId: string): Promise<CimdDocument | undefined> {
    const request = http.createHttp();
    try {
      const acceptHeaders: Record<string, string> = {};
      acceptHeaders['Accept'] = 'application/json';
      const requestOptions: http.HttpRequestOptions = {
        method: http.RequestMethod.GET,
        header: acceptHeaders,
        connectTimeout: 5000,
        readTimeout: 5000,
        expectDataType: http.HttpDataType.STRING,
        usingProxy: false,
        maxLimit: MAX_METADATA_BYTES + 1,
      };
      const response = await request.request(clientId, requestOptions);
      if (response.responseCode !== 200) {
        this.log(`OAuth client metadata document refused (${clientId}): HTTP ${response.responseCode}`);
        return undefined;
      }
      if (response.result === undefined || typeof response.result !== 'string') {
        this.log(`OAuth client metadata document refused (${clientId}): response was not text`);
        return undefined;
      }
      const text = response.result as string;
      if (utf8(text).byteLength > MAX_METADATA_BYTES) {
        this.log(`OAuth client metadata document refused (${clientId}): larger than ${MAX_METADATA_BYTES} bytes`);
        return undefined;
      }
      const responseHeaders = response.header as Record<string, Object>;
      const contentTypeRaw = responseHeaders !== undefined && responseHeaders !== null
        ? responseHeaders['content-type']
        : undefined;
      const contentType = typeof contentTypeRaw === 'string' ? (contentTypeRaw as string).toLowerCase() : '';
      const isJson = contentType.startsWith('application/json') || contentType.includes('+json');
      if (!isJson) {
        this.log(`OAuth client metadata document refused (${clientId}): not JSON`);
        return undefined;
      }
      let parsed: Object;
      try {
        parsed = JSON.parse(text) as Object;
      } catch (error) {
        this.log(`OAuth client metadata document refused (${clientId}): invalid JSON`);
        return undefined;
      }
      if (parsed === null || typeof parsed !== 'object' || Array.isArray(parsed)) {
        return undefined;
      }
      const doc = parsed as Record<string, Object>;
      if (doc['client_id'] !== clientId) {
        this.log(`OAuth client metadata document refused (${clientId}): client_id mismatch`);
        return undefined;
      }
      if (typeof doc['client_name'] !== 'string' || (doc['client_name'] as string).trim().length === 0) {
        this.log(`OAuth client metadata document refused (${clientId}): missing client_name`);
        return undefined;
      }
      if (doc['client_secret'] !== undefined) {
        this.log(`OAuth client metadata document refused (${clientId}): client_secret present`);
        return undefined;
      }
      const authMethods = doc['token_endpoint_auth_methods'];
      const authMethod = doc['token_endpoint_auth_method'];
      let noneAllowed = false;
      if (Array.isArray(authMethods)) {
        noneAllowed = (authMethods as Array<Object>).includes('none');
      } else if (authMethod === 'none') {
        noneAllowed = true;
      }
      if (!noneAllowed) {
        this.log(`OAuth client metadata document refused (${clientId}): token endpoint auth method none missing`);
        return undefined;
      }
      const redirectsRaw = doc['redirect_uris'];
      if (!Array.isArray(redirectsRaw)) {
        this.log(`OAuth client metadata document refused (${clientId}): missing redirect_uris`);
        return undefined;
      }
      const redirects: Array<string> = [];
      const redirectList = redirectsRaw as Array<Object>;
      for (let i = 0; i < redirectList.length; i++) {
        if (typeof redirectList[i] !== 'string' || !isAllowedRedirectUri(redirectList[i] as string)) {
          this.log(`OAuth client metadata document refused (${clientId}): disallowed redirect_uri`);
          return undefined;
        }
        redirects.push(redirectList[i] as string);
      }
      const grantTypes = doc['grant_types'];
      if (grantTypes !== undefined && (!Array.isArray(grantTypes) || !(grantTypes as Array<Object>).includes('authorization_code'))) {
        return undefined;
      }
      const responseTypes = doc['response_types'];
      if (responseTypes !== undefined && (!Array.isArray(responseTypes) || !(responseTypes as Array<Object>).includes('code'))) {
        return undefined;
      }
      return {
        clientName: (doc['client_name'] as string).trim(),
        redirectUris: redirects,
      };
    } catch (error) {
      this.log(`OAuth client metadata document refused (${clientId}): ${error instanceof Error ? error.message : String(error)}`);
      return undefined;
    } finally {
      request.destroy();
    }
  }

  private async handleToken(
    request: ParsedHttpRequest,
    config: ServerConfig,
    baseUrl: string,
  ): Promise<ParsedHttpResponse> {
    const params = parseForm(request.body);
    const grantType = params['grant_type'] ?? '';
    const clientId = params['client_id'] ?? '';
    if (clientId.length === 0) {
      return this.tokenError(400, 'invalid_request', 'client_id is required');
    }
    if (grantType === 'authorization_code') {
      return this.handleAuthorizationCodeGrant(params, config, baseUrl);
    }
    if (grantType === 'refresh_token') {
      return this.handleRefreshGrant(params, config, baseUrl);
    }
    return this.tokenError(400, 'unsupported_grant_type', 'grant_type must be authorization_code or refresh_token');
  }

  private async handleAuthorizationCodeGrant(
    params: Record<string, string>,
    config: ServerConfig,
    baseUrl: string,
  ): Promise<ParsedHttpResponse> {
    const code = params['code'] ?? '';
    const clientId = params['client_id'] ?? '';
    const redirectUri = params['redirect_uri'] ?? '';
    const verifier = params['code_verifier'] ?? '';
    this.prunePending();
    let codeIndex = -1;
    for (let i = 0; i < this.authCodes.length; i++) {
      if (this.authCodes[i].code === code) {
        codeIndex = i;
        break;
      }
    }
    if (codeIndex < 0) {
      return this.tokenError(400, 'invalid_grant', 'authorization code is invalid or expired');
    }
    const record = this.authCodes[codeIndex];
    if (record.expiresAt <= Date.now()) {
      this.authCodes.splice(codeIndex, 1);
      return this.tokenError(400, 'invalid_grant', 'authorization code is invalid or expired');
    }
    if (record.clientId !== clientId) {
      return this.tokenError(400, 'invalid_grant', 'client_id does not match the authorization code');
    }
    if (!redirectMatches(record.redirectUri, redirectUri)) {
      return this.tokenError(400, 'invalid_grant', 'redirect_uri does not match the authorization code');
    }
    if (verifier.length === 0) {
      return this.tokenError(400, 'invalid_request', 'code_verifier is required');
    }
    const computed = base64UrlEncode(sha256(utf8(verifier)));
    if (!constantTimeEquals(computed, record.codeChallenge)) {
      return this.tokenError(400, 'invalid_grant', 'PKCE verification failed');
    }
    const canonicalResource = `${baseUrl}/mcp`;
    if (record.resource !== canonicalResource) {
      return this.tokenError(400, 'invalid_target', 'resource does not match this server');
    }
    this.authCodes.splice(codeIndex, 1);

    let client = this.findClient(record.clientId);
    if (client === undefined || client.revoked) {
      this.clients = this.clients.filter((item: OAuthClientRecord) => item.clientId !== record.clientId);
      client = {
        clientId: record.clientId,
        clientName: record.clientName,
        redirectUris: [],
        isCimd: record.isCimd,
        connections: [],
        createdAt: Date.now(),
        authorized: true,
        revoked: false,
      };
      this.clients.push(client);
    }
    client.authorized = true;
    client.clientName = record.clientName;
    const connectionId = util.generateRandomUUID(true);
    const refreshJti = util.generateRandomUUID(true);
    if (record.isCimd) {
      while (client.connections.length >= MAX_CONNECTIONS_PER_CLIENT) {
        client.connections.shift();
      }
      client.connections.push({ connectionId, refreshJti, createdAt: Date.now(), lastUsedAt: Date.now() });
    } else {
      client.connections = [{ connectionId, refreshJti, createdAt: Date.now(), lastUsedAt: Date.now() }];
    }
    await this.persist();
    return this.issueTokens(clientId, connectionId, canonicalResource, refreshJti);
  }

  private async handleRefreshGrant(
    params: Record<string, string>,
    config: ServerConfig,
    baseUrl: string,
  ): Promise<ParsedHttpResponse> {
    const refreshToken = params['refresh_token'] ?? '';
    const clientId = params['client_id'] ?? '';
    if (refreshToken.length === 0) {
      return this.tokenError(400, 'invalid_request', 'refresh_token is required');
    }
    const payload = this.verifyJwt(refreshToken);
    if (payload === undefined) {
      return this.tokenError(400, 'invalid_grant', 'refresh token is invalid or expired');
    }
    if (payload['typ'] !== 'refresh' || payload['client_id'] !== clientId) {
      return this.tokenError(400, 'invalid_grant', 'refresh token is invalid');
    }
    const canonicalResource = `${baseUrl}/mcp`;
    if (payload['aud'] !== canonicalResource) {
      return this.tokenError(400, 'invalid_target', 'resource does not match this server');
    }
    const connectionIdValue = payload['connection_id'];
    const jtiValue = payload['jti'];
    const connectionId = typeof connectionIdValue === 'string' ? connectionIdValue as string : '';
    const jti = typeof jtiValue === 'string' ? jtiValue as string : '';
    const client = this.findClient(clientId);
    if (client === undefined || client.revoked) {
      return this.tokenError(400, 'invalid_grant', 'client is no longer registered');
    }
    let connection: OAuthConnection | undefined = undefined;
    for (let i = 0; i < client.connections.length; i++) {
      if (client.connections[i].connectionId === connectionId &&
        constantTimeEquals(client.connections[i].refreshJti, jti)) {
        connection = client.connections[i];
        break;
      }
    }
    if (connection === undefined) {
      return this.tokenError(400, 'invalid_grant', 'refresh token has been revoked');
    }
    const newJti = util.generateRandomUUID(true);
    connection.refreshJti = newJti;
    connection.lastUsedAt = Date.now();
    await this.persist();
    return this.issueTokens(clientId, connectionId, canonicalResource, newJti);
  }

  private issueTokens(
    clientId: string,
    connectionId: string,
    resource: string,
    refreshJti: string,
  ): ParsedHttpResponse {
    const issuer = this.issuerForResource(resource);
    const now = Math.floor(Date.now() / 1000);
    const accessPayload: JwtPayload = {
      iss: issuer,
      sub: clientId,
      aud: resource,
      client_id: clientId,
      connection_id: connectionId,
      typ: 'access',
      iat: now,
      exp: now + ACCESS_TTL_SECONDS,
      jti: util.generateRandomUUID(true),
    };
    const accessToken = this.signJwt(accessPayload);
    const refreshPayload: JwtPayload = {
      iss: issuer,
      sub: clientId,
      aud: resource,
      client_id: clientId,
      connection_id: connectionId,
      typ: 'refresh',
      iat: now,
      exp: now + REFRESH_TTL_SECONDS,
      jti: refreshJti,
    };
    const refreshToken = this.signJwt(refreshPayload);
    const tokenBody: TokenResponseBody = {
      access_token: accessToken,
      token_type: 'Bearer',
      expires_in: ACCESS_TTL_SECONDS,
      refresh_token: refreshToken,
      scope: 'mcp',
    };
    const response = jsonResponse(200, 'OK', tokenBody);
    response.extraHeaders = noStoreHeaders();
    return response;
  }

  private tokenError(status: number, error: string, description: string): ParsedHttpResponse {
    const body: OAuthErrorBody = {
      error,
      error_description: description,
    };
    const response = jsonResponse(status, status === 401 ? 'Unauthorized' : 'Bad Request', body);
    response.extraHeaders = noStoreHeaders();
    return response;
  }

  private findClient(clientId: string): OAuthClientRecord | undefined {
    for (let i = 0; i < this.clients.length; i++) {
      if (this.clients[i].clientId === clientId) {
        return this.clients[i];
      }
    }
    return undefined;
  }

  private signJwt(payload: Object): string {
    const header = base64UrlEncode(utf8(JSON.stringify({ alg: 'HS256', typ: 'JWT' })));
    const body = base64UrlEncode(utf8(JSON.stringify(payload)));
    const signingInput = `${header}.${body}`;
    const signature = base64UrlEncode(hmacSha256(utf8(this.secret), utf8(signingInput)));
    return `${signingInput}.${signature}`;
  }

  private verifyJwt(token: string): Record<string, Object> | undefined {
    const parts = token.split('.');
    if (parts.length !== 3) {
      return undefined;
    }
    const expected = base64UrlEncode(hmacSha256(utf8(this.secret), utf8(`${parts[0]}.${parts[1]}`)));
    if (!constantTimeEquals(expected, parts[2])) {
      return undefined;
    }
    let payload: Object;
    try {
      payload = JSON.parse(utf8Decode(base64UrlDecode(parts[1]))) as Object;
    } catch (error) {
      return undefined;
    }
    if (payload === null || typeof payload !== 'object' || Array.isArray(payload)) {
      return undefined;
    }
    const record = payload as Record<string, Object>;
    const exp = record['exp'];
    if (typeof exp !== 'number' || (exp as number) * 1000 <= Date.now()) {
      return undefined;
    }
    return record;
  }

  validateAccessToken(token: string, baseUrl: string): boolean {
    const payload = this.verifyJwt(token);
    if (payload === undefined) {
      return false;
    }
    if (payload['typ'] !== 'access') {
      return false;
    }
    if (payload['aud'] !== `${baseUrl}/mcp`) {
      return false;
    }
    const clientId = payload['client_id'];
    const connectionId = payload['connection_id'];
    if (typeof clientId !== 'string' || typeof connectionId !== 'string') {
      return false;
    }
    const client = this.findClient(clientId as string);
    if (client === undefined || client.revoked) {
      return false;
    }
    for (let i = 0; i < client.connections.length; i++) {
      if (client.connections[i].connectionId === connectionId) {
        client.connections[i].lastUsedAt = Date.now();
        if (Date.now() - this.lastPersist > 60000) {
          this.persist();
        }
        return true;
      }
    }
    return false;
  }
}

export const oauthService: OAuthService = new OAuthService();
