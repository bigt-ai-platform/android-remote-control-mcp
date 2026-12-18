export const APP_VERSION = '1.0.0-harmony';

export type BindingAddress = 'localhost' | 'network' | 'specific';
export type CertificateSource = 'auto' | 'custom';

export interface PrivacyConfig {
  enabled: boolean;
  categories: Array<string>;
  pseudonymize: boolean;
  placeholderFormat: string;
}

export interface ServerConfig {
  port: number;
  bindingAddress: BindingAddress;
  specificBindAddress: string;
  bearerToken: string;
  bearerTokenEnabled: boolean;
  oauthEnabled: boolean;
  deviceSlug: string;
  publicUrlOverride: string;
  httpsEnabled: boolean;
  certificateSource: CertificateSource;
  certificateHostname: string;
  certificatePem: string;
  privateKeyPem: string;
  fileSizeLimitMb: number;
  allowHttpDownloads: boolean;
  allowUnverifiedHttpsCerts: boolean;
  blockLocalNetworkDownloads: boolean;
  downloadTimeoutSeconds: number;
  privacy: PrivacyConfig;
  disabledTools: Array<string>;
  tunnelEnabled: boolean;
  tunnelProvider: string;
  ngrokAuthtoken: string;
  ngrokDomain: string;
  cloudflareTunnelMode: string;
  cloudflareTunnelToken: string;
  arcTunnelBaseAddress: string;
}

export const ALL_PRIVACY_CATEGORIES: Array<string> = [
  'EMAIL',
  'PHONE',
  'CREDIT_CARD',
  'IBAN',
  'IP_ADDRESS',
  'CREDENTIALS',
];

export const PLACEHOLDER_FORMATS: Array<string> = ['category#hash', 'category_hash', 'category-hash'];

export function defaultServerConfig(): ServerConfig {
  return {
    port: 8080,
    bindingAddress: 'network',
    specificBindAddress: '',
    bearerToken: '',
    bearerTokenEnabled: true,
    oauthEnabled: true,
    deviceSlug: '',
    publicUrlOverride: '',
    httpsEnabled: false,
    certificateSource: 'auto',
    certificateHostname: 'android-mcp.local',
    certificatePem: '',
    privateKeyPem: '',
    fileSizeLimitMb: 50,
    allowHttpDownloads: false,
    allowUnverifiedHttpsCerts: false,
    blockLocalNetworkDownloads: false,
    downloadTimeoutSeconds: 60,
    privacy: {
      enabled: false,
      categories: ALL_PRIVACY_CATEGORIES.slice(),
      pseudonymize: true,
      placeholderFormat: 'category#hash',
    },
    disabledTools: ['wake_screen'],
    tunnelEnabled: false,
    tunnelProvider: 'tunnelmole',
    ngrokAuthtoken: '',
    ngrokDomain: '',
    cloudflareTunnelMode: 'free',
    cloudflareTunnelToken: '',
    arcTunnelBaseAddress: 'arc-tunnel.io',
  };
}

function stringArray(value: Object | undefined, fallback: Array<string>): Array<string> {
  if (!Array.isArray(value)) {
    return fallback.slice();
  }
  const result: Array<string> = [];
  const list = value as Array<Object>;
  for (let i = 0; i < list.length; i++) {
    if (typeof list[i] === 'string') {
      result.push(list[i] as string);
    }
  }
  return result;
}

function stringValue(value: Object | undefined, fallback: string): string {
  return typeof value === 'string' ? value as string : fallback;
}

function boolValue(value: Object | undefined, fallback: boolean): boolean {
  return typeof value === 'boolean' ? value as boolean : fallback;
}

function numberValue(value: Object | undefined, fallback: number, min: number, max: number): number {
  if (typeof value !== 'number') {
    return fallback;
  }
  const number = value as number;
  if (!Number.isFinite(number) || number < min || number > max) {
    return fallback;
  }
  return Math.floor(number);
}

export function parseServerConfig(raw: string): ServerConfig {
  const defaults = defaultServerConfig();
  if (raw.length === 0) {
    return defaults;
  }
  let parsed: Object;
  try {
    parsed = JSON.parse(raw) as Object;
  } catch (error) {
    return defaults;
  }
  if (parsed === null || typeof parsed !== 'object' || Array.isArray(parsed)) {
    return defaults;
  }
  const source = parsed as Record<string, Object>;
  const config = defaults;
  config.port = numberValue(source['port'], defaults.port, 1, 65535);
  const binding = stringValue(source['bindingAddress'], defaults.bindingAddress);
  config.bindingAddress = (binding === 'localhost' || binding === 'network' || binding === 'specific')
    ? binding as BindingAddress
    : defaults.bindingAddress;
  config.specificBindAddress = stringValue(source['specificBindAddress'], defaults.specificBindAddress);
  config.bearerToken = stringValue(source['bearerToken'], defaults.bearerToken);
  config.bearerTokenEnabled = boolValue(source['bearerTokenEnabled'], defaults.bearerTokenEnabled);
  config.oauthEnabled = boolValue(source['oauthEnabled'], defaults.oauthEnabled);
  config.deviceSlug = stringValue(source['deviceSlug'], defaults.deviceSlug);
  config.publicUrlOverride = stringValue(source['publicUrlOverride'], defaults.publicUrlOverride);
  config.httpsEnabled = boolValue(source['httpsEnabled'], defaults.httpsEnabled);
  const certSource = stringValue(source['certificateSource'], defaults.certificateSource);
  config.certificateSource = certSource === 'custom' ? 'custom' : 'auto';
  config.certificateHostname = stringValue(source['certificateHostname'], defaults.certificateHostname);
  config.certificatePem = stringValue(source['certificatePem'], defaults.certificatePem);
  config.privateKeyPem = stringValue(source['privateKeyPem'], defaults.privateKeyPem);
  config.fileSizeLimitMb = numberValue(source['fileSizeLimitMb'], defaults.fileSizeLimitMb, 1, 500);
  config.allowHttpDownloads = boolValue(source['allowHttpDownloads'], defaults.allowHttpDownloads);
  config.allowUnverifiedHttpsCerts = boolValue(source['allowUnverifiedHttpsCerts'], defaults.allowUnverifiedHttpsCerts);
  config.blockLocalNetworkDownloads = boolValue(source['blockLocalNetworkDownloads'], defaults.blockLocalNetworkDownloads);
  config.downloadTimeoutSeconds = numberValue(
    source['downloadTimeoutSeconds'], defaults.downloadTimeoutSeconds, 1, 600);
  const privacyRaw = source['privacy'];
  if (privacyRaw !== undefined && privacyRaw !== null && typeof privacyRaw === 'object' && !Array.isArray(privacyRaw)) {
    const privacy = privacyRaw as Record<string, Object>;
    config.privacy.enabled = boolValue(privacy['enabled'], defaults.privacy.enabled);
    config.privacy.categories = stringArray(privacy['categories'], defaults.privacy.categories);
    config.privacy.pseudonymize = boolValue(privacy['pseudonymize'], defaults.privacy.pseudonymize);
    const format = stringValue(privacy['placeholderFormat'], defaults.privacy.placeholderFormat);
    config.privacy.placeholderFormat = PLACEHOLDER_FORMATS.includes(format) ? format : defaults.privacy.placeholderFormat;
  }
  config.disabledTools = stringArray(source['disabledTools'], defaults.disabledTools);
  config.tunnelEnabled = boolValue(source['tunnelEnabled'], defaults.tunnelEnabled);
  const provider = stringValue(source['tunnelProvider'], defaults.tunnelProvider);
  config.tunnelProvider = (provider === 'tunnelmole' || provider === 'arc' || provider === 'cloudflare' || provider === 'ngrok')
    ? provider
    : defaults.tunnelProvider;
  config.ngrokAuthtoken = stringValue(source['ngrokAuthtoken'], defaults.ngrokAuthtoken);
  config.ngrokDomain = stringValue(source['ngrokDomain'], defaults.ngrokDomain);
  const cfMode = stringValue(source['cloudflareTunnelMode'], defaults.cloudflareTunnelMode);
  config.cloudflareTunnelMode = (cfMode === 'free' || cfMode === 'token') ? cfMode : defaults.cloudflareTunnelMode;
  config.cloudflareTunnelToken = stringValue(source['cloudflareTunnelToken'], defaults.cloudflareTunnelToken);
  config.arcTunnelBaseAddress = stringValue(source['arcTunnelBaseAddress'], defaults.arcTunnelBaseAddress);
  return config;
}

export function privacyCategoryEnabled(categories: Array<string>, category: string): boolean {
  return categories.includes(category);
}
