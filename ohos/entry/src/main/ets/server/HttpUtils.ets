import { ParsedHttpResponse } from '../data/Models';
import { ServerConfig } from '../data/ServerConfig';
import { connection } from '@kit.NetworkKit';

export interface SplitPath {
  path: string;
  query: string;
}

export function splitPath(rawPath: string): SplitPath {
  const question = rawPath.indexOf('?');
  if (question < 0) {
    return { path: rawPath, query: '' };
  }
  return { path: rawPath.substring(0, question), query: rawPath.substring(question + 1) };
}

export function urlDecode(value: string): string {
  const normalized = value.replace(/\+/g, ' ');
  try {
    return decodeURIComponent(normalized);
  } catch (error) {
    return normalized;
  }
}

export function parseQuery(query: string): Record<string, string> {
  const result: Record<string, string> = {};
  if (query.length === 0) {
    return result;
  }
  const pairs = query.split('&');
  for (let i = 0; i < pairs.length; i++) {
    if (pairs[i].length === 0) {
      continue;
    }
    const equals = pairs[i].indexOf('=');
    const key = equals < 0 ? pairs[i] : pairs[i].substring(0, equals);
    const value = equals < 0 ? '' : pairs[i].substring(equals + 1);
    const decodedKey = urlDecode(key);
    if (result[decodedKey] === undefined) {
      result[decodedKey] = urlDecode(value);
    }
  }
  return result;
}

export function parseForm(body: string): Record<string, string> {
  return parseQuery(body);
}

export function htmlEscape(value: string): string {
  return value
    .split('&').join('&amp;')
    .split('<').join('&lt;')
    .split('>').join('&gt;')
    .split('"').join('&quot;')
    .split('\'').join('&#39;');
}

export function jsonResponse(status: number, reason: string, value: Object): ParsedHttpResponse {
  return {
    status,
    reason,
    contentType: 'application/json',
    body: JSON.stringify(value),
  };
}

export function textResponse(status: number, reason: string, contentType: string, body: string): ParsedHttpResponse {
  return {
    status,
    reason,
    contentType,
    body,
  };
}

export function htmlResponse(status: number, reason: string, body: string): ParsedHttpResponse {
  return textResponse(status, reason, 'text/html; charset=utf-8', body);
}

export function redirectResponse(location: string): ParsedHttpResponse {
  const response = textResponse(302, 'Found', 'text/plain; charset=utf-8', '');
  const headers: Record<string, string> = {};
  headers['Location'] = location;
  response.extraHeaders = headers;
  return response;
}

function localIp(): string {
  try {
    const net = connection.getDefaultNetSync();
    const props = connection.getConnectionPropertiesSync(net);
    for (let i = 0; i < props.linkAddresses.length; i++) {
      const address = props.linkAddresses[i].address.address;
      if (address.length > 0 && address !== '::1' && address !== '127.0.0.1') {
        return address;
      }
    }
  } catch (error) {
    // Fall back to loopback.
  }
  return '127.0.0.1';
}

function firstHeaderValue(value: string): string {
  const comma = value.indexOf(',');
  return (comma >= 0 ? value.substring(0, comma) : value).trim();
}

export function baseUrlFromRequest(headers: Record<string, string>, config: ServerConfig): string {
  const override = config.publicUrlOverride.trim();
  if (override.length > 0) {
    return override.endsWith('/') ? override.substring(0, override.length - 1) : override;
  }
  const forwardedProto = headers['x-forwarded-proto'] !== undefined
    ? firstHeaderValue(headers['x-forwarded-proto']).toLowerCase()
    : '';
  const scheme = forwardedProto === 'https' || forwardedProto === 'http'
    ? forwardedProto
    : (config.httpsEnabled ? 'https' : 'http');
  let host = headers['x-forwarded-host'] !== undefined
    ? firstHeaderValue(headers['x-forwarded-host'])
    : '';
  if (host.length === 0) {
    host = headers['host'] !== undefined ? headers['host'].trim() : '';
  }
  if (host.length === 0) {
    host = `${localIp()}:${config.port}`;
  }
  return `${scheme}://${host}`;
}

export interface UrlParts {
  scheme: string;
  host: string;
  port: string;
  path: string;
  query: string;
  fragment: string;
  rawAuthority: string;
  hasUserInfo: boolean;
}

export function parseUrl(raw: string): UrlParts | undefined {
  const schemeIndex = raw.indexOf('://');
  if (schemeIndex <= 0) {
    return undefined;
  }
  const scheme = raw.substring(0, schemeIndex).toLowerCase();
  const rest = raw.substring(schemeIndex + 3);
  let authorityEnd = rest.length;
  const slash = rest.indexOf('/');
  const question = rest.indexOf('?');
  const hash = rest.indexOf('#');
  if (slash >= 0 && slash < authorityEnd) authorityEnd = slash;
  if (question >= 0 && question < authorityEnd) authorityEnd = question;
  if (hash >= 0 && hash < authorityEnd) authorityEnd = hash;
  const rawAuthority = rest.substring(0, authorityEnd);
  let remainder = rest.substring(authorityEnd);
  let fragment = '';
  const fragmentIndex = remainder.indexOf('#');
  if (fragmentIndex >= 0) {
    fragment = remainder.substring(fragmentIndex + 1);
    remainder = remainder.substring(0, fragmentIndex);
  }
  let query = '';
  const queryIndex = remainder.indexOf('?');
  if (queryIndex >= 0) {
    query = remainder.substring(queryIndex + 1);
    remainder = remainder.substring(0, queryIndex);
  }
  const path = remainder.length === 0 ? '/' : remainder;
  const at = rawAuthority.lastIndexOf('@');
  const hasUserInfo = at >= 0;
  const hostPort = hasUserInfo ? rawAuthority.substring(at + 1) : rawAuthority;
  let host = hostPort;
  let port = '';
  if (hostPort.startsWith('[')) {
    const close = hostPort.indexOf(']');
    if (close < 0) {
      return undefined;
    }
    host = hostPort.substring(0, close + 1);
    if (close + 1 < hostPort.length) {
      if (hostPort.charAt(close + 1) !== ':') {
        return undefined;
      }
      port = hostPort.substring(close + 2);
    }
  } else {
    const colon = hostPort.indexOf(':');
    if (colon >= 0) {
      host = hostPort.substring(0, colon);
      port = hostPort.substring(colon + 1);
    }
  }
  return { scheme, host, port, path, query, fragment, rawAuthority, hasUserInfo };
}
