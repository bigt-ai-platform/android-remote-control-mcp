import { http, connection } from '@kit.NetworkKit';
import { fileIo } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import {
  addProp,
  ArgReader,
  arr,
  bool,
  errorResult,
  integer,
  JsonSchema,
  messageOf,
  objectSchema,
  schemaObject,
  str,
  textContent,
  toToolSchema,
  ToolHandler,
  untrustedTextResult,
} from './ToolTypes';
import { CallToolResult, ToolDefinition } from '../data/Models';
import { appRuntime } from '../data/AppRuntime';
import { parseUrl } from '../server/HttpUtils';
import {
  appendTextFile,
  deleteFile,
  ensureParentDirectory,
  listStorageLocations,
  mimeTypeForName,
  readBytesFile,
  readTextFile,
  resolveLocationPath,
  validateLocationEntryType,
  writeBytesFile,
  writeTextFile,
} from '../services/FileService';

interface FileEntryJson {
  name: string;
  path: string;
  is_directory: boolean;
  size: number;
  last_modified: number | null;
  mime_type: string | null;
}

interface ListFilesResult {
  files: Array<FileEntryJson>;
  total_count: number;
  has_more: boolean;
}

function compareEntries(a: FileEntryJson, b: FileEntryJson): number {
  if (a.is_directory !== b.is_directory) {
    return a.is_directory ? -1 : 1;
  }
  return a.name.localeCompare(b.name);
}

function isPrivateIpv4(address: string): boolean {
  const parts = address.split('.');
  if (parts.length !== 4) return false;
  const first = Number.parseInt(parts[0], 10);
  const second = Number.parseInt(parts[1], 10);
  if (!Number.isFinite(first) || !Number.isFinite(second)) return false;
  if (first === 10 || first === 127 || first === 0) return true;
  if (first === 169 && second === 254) return true;
  if (first === 172 && second >= 16 && second <= 31) return true;
  if (first === 192 && second === 168) return true;
  if (first === 100 && second >= 64 && second <= 127) return true;
  return false;
}

function isPrivateAddress(address: string): boolean {
  const lower = address.toLowerCase();
  if (lower === '::1' || lower === '::') return true;
  if (lower.startsWith('fe80:') || lower.startsWith('fc') || lower.startsWith('fd')) return true;
  if (lower.startsWith('::ffff:')) {
    return isPrivateIpv4(lower.substring(7));
  }
  return isPrivateIpv4(lower);
}

async function assertPublicDownloadHost(host: string): Promise<void> {
  const normalized = host.startsWith('[') && host.endsWith(']') ? host.substring(1, host.length - 1) : host;
  if (isPrivateAddress(normalized)) {
    throw new Error('Action failed: downloads from local network addresses are blocked in the app settings');
  }
  let addresses: Array<string> = [];
  if (/^[0-9.]+$/.test(normalized) || normalized.includes(':')) {
    addresses = [normalized];
  } else {
    try {
      const resolved = await connection.getAddressesByName(normalized);
      for (let i = 0; i < resolved.length; i++) {
        addresses.push(resolved[i].address);
      }
    } catch (error) {
      throw new Error(`Action failed: download failed (${messageOf(error as Object)})`);
    }
  }
  for (let i = 0; i < addresses.length; i++) {
    if (isPrivateAddress(addresses[i])) {
      throw new Error('Action failed: downloads from local network addresses are blocked in the app settings');
    }
  }
}

export class FileTools {
  register(handlers: Array<ToolHandler>): void {
    this.addTool(handlers, 'list_storage_locations', 'Lists the storage locations the file tools can use.', schemaObject(), async () => {
      const locations = listStorageLocations();
      return untrustedTextResult(JSON.stringify(locations));
    });

    const listSchema = schemaObject();
    addProp(listSchema, 'location_id', str('Storage location id.'), true);
    addProp(listSchema, 'path', str('Folder inside the location.'), false);
    addProp(listSchema, 'offset', integer('Entries to skip.', 0), false);
    addProp(listSchema, 'limit', integer('Entries to return.', 1, 200), false);
    this.addTool(handlers, 'list_files', 'Lists files and folders in a storage location.', listSchema, async (args) => {
      const reader = new ArgReader(args);
      const locationId = reader.requireString('location_id');
      const relPath = reader.optionalString('path', '');
      const offset = reader.optionalInt('offset', 0);
      const limit = reader.optionalInt('limit', 200);
      if (offset < 0) throw new Error('offset: must be 0 or more');
      if (limit < 1 || limit > 200) throw new Error('limit: must be between 1 and 200');
      const dir = resolveLocationPath(locationId, relPath);
      if (!fileIo.accessSync(dir)) {
        throw new Error('Action failed: the folder does not exist');
      }
      if (!fileIo.statSync(dir).isDirectory()) {
        throw new Error('Action failed: path is not a folder');
      }
      const names = fileIo.listFileSync(dir);
      const entries: Array<FileEntryJson> = [];
      for (let i = 0; i < names.length; i++) {
        const name = names[i];
        const full = dir.endsWith('/') ? `${dir}${name}` : `${dir}/${name}`;
        const normalizedRel = relPath.length > 0 ? `${relPath.replace(/\/$/, '')}/${name}` : name;
        try {
          const stat = fileIo.statSync(full);
          entries.push({
            name,
            path: `${locationId}/${normalizedRel}`,
            is_directory: stat.isDirectory(),
            size: stat.isDirectory() ? 0 : stat.size,
            last_modified: stat.isDirectory() ? null : stat.mtime * 1000,
            mime_type: stat.isDirectory() ? null : mimeTypeForName(name),
          });
        } catch (error) {
          // Skip entries that disappeared during listing.
        }
      }
      entries.sort(compareEntries);
      const total = entries.length;
      const start = Math.min(offset, total);
      const end = Math.min(start + limit, total);
      const page: Array<FileEntryJson> = [];
      for (let i = start; i < end; i++) {
        page.push(entries[i]);
      }
      const result: ListFilesResult = { files: page, total_count: total, has_more: end < total };
      return untrustedTextResult(JSON.stringify(result));
    });

    const readSchema = schemaObject();
    addProp(readSchema, 'location_id', str('Storage location id.'), true);
    addProp(readSchema, 'path', str('File inside the location.'), true);
    addProp(readSchema, 'offset', integer('First line to return, counting from 1.', 1), false);
    addProp(readSchema, 'limit', integer('Lines to return.', 1, 200), false);
    this.addTool(handlers, 'read_file', 'Reads a text file a page of lines at a time.', readSchema, async (args) => {
      const reader = new ArgReader(args);
      const locationId = reader.requireString('location_id');
      const path = reader.requireString('path');
      const offset = reader.optionalInt('offset', 1);
      const limit = reader.optionalInt('limit', 200);
      if (offset < 1) throw new Error('offset: must be 1 or more');
      if (limit < 1 || limit > 200) throw new Error('limit: must be between 1 and 200');
      const full = resolveLocationPath(locationId, path);
      if (!fileIo.accessSync(full)) {
        throw new Error('Action failed: file does not exist');
      }
      const content = readTextFile(full);
      const lines = content.split('\n');
      const total = lines.length;
      const start = offset - 1;
      if (start >= total) {
        return untrustedTextResult(`1| (file is empty)`);
      }
      const out: Array<string> = [];
      const end = Math.min(total, start + limit);
      for (let i = start; i < end; i++) {
        out.push(`${i + 1}| ${lines[i]}`);
      }
      if (end < total) {
        out.push(`--- More lines available. Use offset=${end + 1} to continue reading. Total lines: ${total} ---`);
      }
      return untrustedTextResult(out.join('\n'));
    });

    this.registerWriteTool(handlers, 'write_file', 'Writes content to a file, replacing it.', false);
    this.registerWriteTool(handlers, 'append_file', 'Appends content to an existing file.', true);

    const replaceSchema = schemaObject();
    addProp(replaceSchema, 'location_id', str('Storage location id.'), true);
    addProp(replaceSchema, 'path', str('File inside the location.'), true);
    addProp(replaceSchema, 'old_string', str('Text to find.'), true);
    addProp(replaceSchema, 'new_string', str('Text to put in its place.'), true);
    addProp(replaceSchema, 'replace_all', bool('Replace every occurrence.'), false);
    this.addTool(handlers, 'file_replace', 'Replaces text in a file.', replaceSchema, async (args) => {
      const reader = new ArgReader(args);
      const locationId = reader.requireString('location_id');
      const path = reader.requireString('path');
      const oldString = reader.requireString('old_string');
      const newString = reader.requireString('new_string', true);
      const replaceAll = reader.optionalBool('replace_all', false);
      const full = resolveLocationPath(locationId, path);
      validateLocationEntryType(locationId, path);
      if (!fileIo.accessSync(full)) throw new Error('Action failed: file does not exist');
      let content = readTextFile(full);
      if (!content.includes(oldString)) {
        throw new Error('Action failed: old_string is not in the file');
      }
      let count = 0;
      if (replaceAll) {
        const parts = content.split(oldString);
        count = parts.length - 1;
        content = parts.join(newString);
      } else {
        const index = content.indexOf(oldString);
        content = content.substring(0, index) + newString + content.substring(index + oldString.length);
        count = 1;
      }
      writeTextFile(full, content);
      return textContent(`Replaced ${count} occurrence(s) in: ${path}`);
    });

    const downloadSchema = schemaObject();
    addProp(downloadSchema, 'location_id', str('Storage location id.'), true);
    addProp(downloadSchema, 'path', str('File to create inside the location.'), true);
    addProp(downloadSchema, 'url', str('HTTP or HTTPS address to download.'), true);
    this.addTool(handlers, 'download_from_url', 'Downloads a URL into a file of a location.', downloadSchema, async (args) => {
      const reader = new ArgReader(args);
      const locationId = reader.requireString('location_id');
      const path = reader.requireString('path');
      const url = reader.requireString('url');
      if (!/^https?:\/\//i.test(url)) {
        throw new Error('url: must be an HTTP or HTTPS address');
      }
      const config = appRuntime.config;
      const parsed = parseUrl(url);
      if (parsed === undefined) {
        throw new Error('url: must be an HTTP or HTTPS address');
      }
      if (parsed.scheme === 'http' && !config.allowHttpDownloads) {
        throw new Error('Action failed: HTTP downloads are not allowed. Enable \'Allow HTTP Downloads\' in the app settings, or use an HTTPS URL.');
      }
      if (config.blockLocalNetworkDownloads) {
        await assertPublicDownloadHost(parsed.host);
      }
      const limitBytes = config.fileSizeLimitMb * 1024 * 1024;
      const full = resolveLocationPath(locationId, path);
      validateLocationEntryType(locationId, path);
      ensureParentDirectory(full);
      const timeoutMs = config.downloadTimeoutSeconds * 1000;
      const request = http.createHttp();
      try {
        const response = await request.request(url, {
          method: http.RequestMethod.GET,
          expectDataType: http.HttpDataType.ARRAY_BUFFER,
          connectTimeout: Math.min(timeoutMs, 15000),
          readTimeout: timeoutMs,
          usingCache: false,
          maxLimit: limitBytes + 1,
          remoteValidation: config.allowUnverifiedHttpsCerts ? 'skip' : 'system',
        });
        if (response.responseCode < 200 || response.responseCode >= 300) {
          throw new Error(`Action failed: download failed with HTTP status ${response.responseCode}`);
        }
        const result = response.result;
        if (!(result instanceof ArrayBuffer)) {
          throw new Error('Action failed: download returned no binary data');
        }
        const data = result as ArrayBuffer;
        if (data.byteLength > limitBytes) {
          throw new Error(`Action failed: Download exceeds the configured file size limit of ${config.fileSizeLimitMb} MB.`);
        }
        writeBytesFile(full, data);
        return textContent(`File downloaded successfully. Size: ${data.byteLength} bytes. Saved to: ${locationId}/${path}`);
      } catch (error) {
        if (error instanceof Error && error.message.startsWith('Action failed:')) {
          throw error;
        }
        const msg = messageOf(error as Object);
        if (msg.toLowerCase().includes('limit') || msg.toLowerCase().includes('size')) {
          throw new Error(`Action failed: Download exceeds the configured file size limit of ${config.fileSizeLimitMb} MB.`);
        }
        throw new Error(`Action failed: download failed (${msg})`);
      } finally {
        request.destroy();
      }
    });

    const deleteSchema = schemaObject();
    addProp(deleteSchema, 'location_id', str('Storage location id.'), true);
    addProp(deleteSchema, 'path', str('File inside the location.'), true);
    this.addTool(handlers, 'delete_file', 'Deletes one file of a storage location.', deleteSchema, async (args) => {
      const reader = new ArgReader(args);
      const locationId = reader.requireString('location_id');
      const path = reader.requireString('path');
      const full = resolveLocationPath(locationId, path);
      deleteFile(full);
      return textContent(`File deleted successfully: ${path}`);
    });
  }

  private registerWriteTool(handlers: Array<ToolHandler>, name: string, description: string, append: boolean): void {
    const schema = schemaObject();
    addProp(schema, 'location_id', str('Storage location id.'), true);
    addProp(schema, 'path', str('File inside the location.'), true);
    addProp(schema, 'content', str('Text content.'), true);
    this.addTool(handlers, name, description, schema, async (args) => {
      const reader = new ArgReader(args);
      const locationId = reader.requireString('location_id');
      const path = reader.requireString('path');
      const content = reader.requireString('content', true);
      const config = appRuntime.config;
      const limitBytes = config.fileSizeLimitMb * 1024 * 1024;
      const contentBytes = new util.TextEncoder().encodeInto(content).byteLength;
      if (contentBytes > limitBytes) {
        throw new Error(`Content size exceeds the configured file size limit of ${config.fileSizeLimitMb} MB.`);
      }
      const full = resolveLocationPath(locationId, path);
      validateLocationEntryType(locationId, path);
      if (append) {
        if (fileIo.accessSync(full)) {
          let existing = 0;
          try {
            existing = fileIo.statSync(full).size;
          } catch (error) {
            existing = 0;
          }
          if (existing + contentBytes > limitBytes) {
            throw new Error(`Appending this content would exceed the configured file size limit of ${config.fileSizeLimitMb} MB. Current file size: ${existing} bytes, appended content: ${contentBytes} bytes.`);
          }
        }
        appendTextFile(full, content);
        return textContent(`Content appended successfully to: ${path}`);
      }
      writeTextFile(full, content);
      return textContent(`File written successfully: ${path}`);
    });
  }

  private addTool(handlers: Array<ToolHandler>, name: string, description: string, schema: JsonSchema, handler: (args: Record<string, Object>) => Promise<CallToolResult>): void {
    handlers.push(new ToolHandler(
      new ToolDefinition(name, description, toToolSchema(schema)),
      async (args: Record<string, Object>): Promise<CallToolResult> => {
        try {
          return await handler(args);
        } catch (error) {
          return errorResult(messageOf(error as Object));
        }
      },
    ));
  }
}
