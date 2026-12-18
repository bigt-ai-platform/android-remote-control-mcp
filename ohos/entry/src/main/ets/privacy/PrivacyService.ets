import { appRuntime } from '../data/AppRuntime';
import { privacyCategoryEnabled, ServerConfig } from '../data/ServerConfig';

interface MatchRange {
  start: number;
  end: number;
  category: string;
  value: string;
}

function fnv1a(text: string): string {
  let hash = 0x811c9dc5;
  for (let i = 0; i < text.length; i++) {
    hash = (hash ^ text.charCodeAt(i)) >>> 0;
    hash = Math.imul(hash, 0x01000193) >>> 0;
  }
  return hash.toString(36).padStart(5, '0').slice(0, 5);
}

function luhnValid(digits: string): boolean {
  if (digits.length < 13 || digits.length > 19) {
    return false;
  }
  let sum = 0;
  let double = false;
  for (let i = digits.length - 1; i >= 0; i--) {
    let value = digits.charCodeAt(i) - 48;
    if (value < 0 || value > 9) {
      return false;
    }
    if (double) {
      value *= 2;
      if (value > 9) {
        value -= 9;
      }
    }
    sum += value;
    double = !double;
  }
  return sum % 10 === 0;
}

function ibanValid(raw: string): boolean {
  const compact = raw.replace(/ /g, '').toUpperCase();
  if (compact.length < 15 || compact.length > 34) {
    return false;
  }
  const rearranged = compact.substring(4) + compact.substring(0, 4);
  let remainder = 0;
  for (let i = 0; i < rearranged.length; i++) {
    const code = rearranged.charCodeAt(i);
    if (code >= 48 && code <= 57) {
      remainder = (remainder * 10 + (code - 48)) % 97;
    } else if (code >= 65 && code <= 90) {
      const value = code - 55;
      remainder = (remainder * 100 + value) % 97;
    } else {
      return false;
    }
  }
  return remainder === 1;
}

function ipv4Valid(text: string): boolean {
  const parts = text.split('.');
  if (parts.length !== 4) {
    return false;
  }
  for (let i = 0; i < parts.length; i++) {
    if (parts[i].length === 0 || parts[i].length > 3) {
      return false;
    }
    const value = Number.parseInt(parts[i], 10);
    if (!Number.isFinite(value) || value < 0 || value > 255) {
      return false;
    }
    if (parts[i].length > 1 && parts[i].startsWith('0')) {
      return false;
    }
  }
  return true;
}

function phoneValid(value: string): boolean {
  const trimmed = value.trim();
  if (trimmed.length === 0) return false;
  if (trimmed.includes(':')) return false;
  if (/\d{4}[-/.]\d{1,2}[-/.]\d{1,2}/.test(trimmed)) return false;
  if (/^(19|20)\d{6}$/.test(trimmed)) return false;
  if (/^\d{1,2}[.:]\d{2}[.:]\d{2}/.test(trimmed)) return false;
  if (/^\d{4}-\d{2}-\d{2}T/.test(trimmed)) return false;
  const digits = trimmed.replace(/\D/g, '');
  if (digits.length < 7 || digits.length > 15) return false;
  if (/^\d+$/.test(trimmed) && digits.length === 8 && (trimmed.startsWith('19') || trimmed.startsWith('20'))) return false;
  return true;
}

function ipv6Valid(value: string): boolean {
  if (value.includes('::')) {
    const parts = value.split('::');
    if (parts.length !== 2) return false;
    const left = parts[0].length === 0 ? [] : parts[0].split(':');
    const right = parts[1].length === 0 ? [] : parts[1].split(':');
    if (left.length + right.length > 7) return false;
    const all = left.concat(right);
    for (let i = 0; i < all.length; i++) {
      if (!/^[0-9A-Fa-f]{1,4}$/.test(all[i])) return false;
    }
    return all.length > 0;
  }
  const groups = value.split(':');
  if (groups.length !== 8) return false;
  for (let i = 0; i < groups.length; i++) {
    if (!/^[0-9A-Fa-f]{1,4}$/.test(groups[i])) return false;
  }
  return true;
}

function collectRegex(text: string, pattern: RegExp, category: string, validator?: (value: string) => boolean): Array<MatchRange> {
  const ranges: Array<MatchRange> = [];
  const regex = new RegExp(pattern.source, pattern.flags);
  let match = regex.exec(text);
  while (match !== null) {
    const value = match[0];
    if (value.length > 0 && (validator === undefined || validator(value))) {
      ranges.push({ start: match.index, end: match.index + value.length, category, value });
    }
    if (match.index === regex.lastIndex) {
      regex.lastIndex++;
    }
    match = regex.exec(text);
  }
  return ranges;
}

function collectCredentials(text: string): Array<MatchRange> {
  const patterns: Array<RegExp> = [
    /eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}/g,
    /\bsk-[A-Za-z0-9_-]{20,}\b/g,
    /\bAKIA[0-9A-Z]{16}\b/g,
    /\bgh[pousr]_[A-Za-z0-9]{20,}\b/g,
    /\bxox[baprs]-[A-Za-z0-9-]{10,}\b/g,
    /\bAIza[0-9A-Za-z_-]{35}\b/g,
    /\bBearer\s+[A-Za-z0-9._~+/-]{16,}=*/g,
  ];
  const ranges: Array<MatchRange> = [];
  for (let i = 0; i < patterns.length; i++) {
    const found = collectRegex(text, patterns[i], 'CREDENTIALS');
    for (let j = 0; j < found.length; j++) {
      ranges.push(found[j]);
    }
  }
  return ranges;
}

export class PrivacyService {
  private readonly placeholderValues: Map<string, string> = new Map<string, string>();

  isEnabled(): boolean {
    return appRuntime.config.privacy.enabled;
  }

  redactText(text: string): string {
    const config = appRuntime.config;
    if (!config.privacy.enabled || text.length === 0) {
      return text;
    }
    const categories = config.privacy.categories;
    let current = text;
    if (privacyCategoryEnabled(categories, 'EMAIL')) {
      current = this.replaceMatches(current, collectRegex(current, /[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}/g, 'EMAIL'), config);
    }
    if (privacyCategoryEnabled(categories, 'IBAN')) {
      current = this.replaceMatches(current, collectRegex(current, /\b[A-Z]{2}\d{2}(?:[ ]?[A-Z0-9]){11,30}\b/g, 'IBAN', ibanValid), config);
    }
    if (privacyCategoryEnabled(categories, 'CREDIT_CARD')) {
      current = this.replaceMatches(current, collectRegex(current, /\b(?:\d[ -]?){13,19}\b/g, 'CREDIT_CARD', (value: string) => {
        return luhnValid(value.replace(/[ -]/g, ''));
      }), config);
    }
    if (privacyCategoryEnabled(categories, 'IP_ADDRESS')) {
      current = this.replaceMatches(current, collectRegex(current, /\b(?:\d{1,3}\.){3}\d{1,3}\b/g, 'IP_ADDRESS', ipv4Valid), config);
      current = this.replaceMatches(current,
        collectRegex(current, /(?:(?:[0-9A-Fa-f]{1,4}:){2,7}[0-9A-Fa-f]{0,4})/g, 'IP_ADDRESS', ipv6Valid),
        config);
    }
    if (privacyCategoryEnabled(categories, 'PHONE')) {
      current = this.replaceMatches(current, collectRegex(current, /(?:\+?\d[\d\s().-]{5,}\d)/g, 'PHONE', phoneValid), config);
    }
    if (privacyCategoryEnabled(categories, 'CREDENTIALS')) {
      current = this.replaceMatches(current, collectCredentials(current), config);
    }
    return current;
  }

  private replaceMatches(text: string, matches: Array<MatchRange>, config: ServerConfig): string {
    if (matches.length === 0) {
      return text;
    }
    const ordered = matches.slice().sort((a: MatchRange, b: MatchRange) => a.start - b.start || b.end - a.end);
    const accepted: Array<MatchRange> = [];
    let lastEnd = -1;
    for (let i = 0; i < ordered.length; i++) {
      const match = ordered[i];
      if (match.start < lastEnd) {
        continue;
      }
      accepted.push(match);
      lastEnd = match.end;
    }
    if (accepted.length === 0) {
      return text;
    }
    let result = '';
    let cursor = 0;
    for (let i = 0; i < accepted.length; i++) {
      const match = accepted[i];
      result += text.substring(cursor, match.start);
      result += this.replacement(match.value, match.category, config);
      cursor = match.end;
    }
    result += text.substring(cursor);
    return result;
  }

  private replacement(value: string, category: string, config: ServerConfig): string {
    if (!config.privacy.pseudonymize) {
      return `[REDACTED_${category}]`;
    }
    const format = config.privacy.placeholderFormat;
    const hash = fnv1a(`${category}:${value}`);
    let placeholder = `${category}#${hash}`;
    if (format === 'category_hash') {
      placeholder = `${category}_${hash}`;
    } else if (format === 'category-hash') {
      placeholder = `${category}-${hash}`;
    }
    this.placeholderValues.set(placeholder, value);
    return placeholder;
  }

  substituteText(text: string): string {
    if (this.placeholderValues.size === 0 || text.length === 0) {
      return text;
    }
    let result = text;
    this.placeholderValues.forEach((value: string, placeholder: string) => {
      if (result.includes(placeholder)) {
        result = result.split(placeholder).join(value);
      }
    });
    return result;
  }

  substituteValue(value: Object | null | undefined): Object | null | undefined {
    if (value === null || value === undefined) {
      return value;
    }
    if (typeof value === 'string') {
      return this.substituteText(value as string);
    }
    if (Array.isArray(value)) {
      const list = value as Array<Object>;
      const result: Array<Object> = [];
      for (let i = 0; i < list.length; i++) {
        const substituted = this.substituteValue(list[i]);
        result.push(substituted === undefined || substituted === null ? '' as Object : substituted);
      }
      return result;
    }
    if (typeof value === 'object') {
      const source = value as Record<string, Object>;
      const result: Record<string, Object> = {};
      const keys = Object.keys(source);
      for (let i = 0; i < keys.length; i++) {
        const substituted = this.substituteValue(source[keys[i]]);
        if (substituted !== undefined && substituted !== null) {
          result[keys[i]] = substituted;
        }
      }
      return result;
    }
    return value;
  }

  substituteArguments(args: Record<string, Object>): Record<string, Object> {
    const substituted = this.substituteValue(args);
    const result = (substituted !== undefined && substituted !== null ? substituted : {}) as Record<string, Object>;
    if (appRuntime.config.privacy.enabled) {
      this.rejectUnknownPlaceholder(result);
    }
    return result;
  }

  private rejectUnknownPlaceholder(value: Object): void {
    if (typeof value === 'string') {
      const text = value as string;
      const match = /(?:EMAIL|PHONE|CREDIT_CARD|IBAN|IP_ADDRESS|CREDENTIALS)[#_-][a-z0-9]{5}/.exec(text);
      if (match !== null) {
        throw new Error('unknown placeholder, the value must be in clear text');
      }
      return;
    }
    if (Array.isArray(value)) {
      const list = value as Array<Object>;
      for (let i = 0; i < list.length; i++) {
        this.rejectUnknownPlaceholder(list[i]);
      }
      return;
    }
    if (typeof value === 'object' && value !== null) {
      const source = value as Record<string, Object>;
      const keys = Object.keys(source);
      for (let i = 0; i < keys.length; i++) {
        this.rejectUnknownPlaceholder(source[keys[i]]);
      }
    }
  }

  redactResultText(text: string): string {
    return this.redactText(text);
  }
}

export const privacyService: PrivacyService = new PrivacyService();
