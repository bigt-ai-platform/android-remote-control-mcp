import { connection } from '@kit.NetworkKit';
import { fileIo } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import {
  addProp,
  ArgReader,
  errorResult,
  JsonSchema,
  makeImageContent,
  messageOf,
  schemaObject,
  str,
  textContent,
  toToolSchema,
  ToolHandler,
  UNTRUSTED_CONTENT_WARNING,
} from './ToolTypes';
import { CallToolResult, ToolContent, ToolDefinition } from '../data/Models';
import { appRuntime, SharedFileItem, SharedTextItem } from '../data/AppRuntime';
import {
  base64Encode,
  mimeTypeForName,
  readBytesFile,
  resolveLocationPath,
} from '../services/FileService';
import { getAppController } from '../app/AppController';

function randomToken(): string {
  return util.generateRandomUUID(true).replace(/-/g, '');
}

function deviceIp(): string {
  try {
    const net = connection.getDefaultNetSync();
    const props = connection.getConnectionPropertiesSync(net);
    for (let i = 0; i < props.linkAddresses.length; i++) {
      const addr = props.linkAddresses[i].address;
      if (addr.address.length > 0 && addr.address !== '::1' && addr.address !== '127.0.0.1') {
        return addr.address;
      }
    }
  } catch (error) {
    // Fall back to loopback.
  }
  return '127.0.0.1';
}

function baseUrl(): string {
  const config = appRuntime.config;
  const override = config.publicUrlOverride.trim();
  if (override.length > 0) {
    return override.endsWith('/') ? override.substring(0, override.length - 1) : override;
  }
  if (appRuntime.tunnelUrl.length > 0) {
    return appRuntime.tunnelUrl;
  }
  const port = getAppController().snapshot().port;
  const scheme = config.httpsEnabled ? 'https' : 'http';
  return `${scheme}://${deviceIp()}:${port}`;
}

function readUriBytes(uri: string): ArrayBuffer | undefined {
  try {
    let path = uri;
    if (path.startsWith('file://')) {
      path = path.substring(7);
    }
    if (!fileIo.accessSync(path)) {
      return undefined;
    }
    return readBytesFile(path);
  } catch (error) {
    return undefined;
  }
}

export class SharingTools {
  register(handlers: Array<ToolHandler>): void {
    this.addTool(handlers, 'get_shared_content', 'Returns everything shared to the app since the previous call and empties the inbox.', schemaObject(), async () => {
      const items = appRuntime.sharedItems;
      appRuntime.sharedItems = [];
      if (items.length === 0) {
        return textContent(`${UNTRUSTED_CONTENT_WARNING}\nNothing is waiting in the shared content inbox. Share content to MobileMCP from another app and call this tool again.`);
      }
      const content: Array<ToolContent> = [{ type: 'text', text: UNTRUSTED_CONTENT_WARNING }];
      for (let i = 0; i < items.length; i++) {
        const item = items[i];
        const textItem = item as SharedTextItem;
        if (textItem.kind === 'text') {
          content.push({ type: 'text', text: textItem.text });
          continue;
        }
        const fileItem = item as SharedFileItem;
        const name = fileItem.name;
        let mime = fileItem.mimeType;
        if (mime.length === 0) {
          mime = mimeTypeForName(name) ?? 'application/octet-stream';
        }
        const data = readUriBytes(fileItem.uri);
        const size = data !== undefined ? data.byteLength : fileItem.size;
        if (data !== undefined && (mime.startsWith('text/') || mime === 'application/json')) {
          const text = data.byteLength === 0
            ? ''
            : util.TextDecoder.create('utf-8').decodeToString(new Uint8Array(data));
          content.push({ type: 'text', text: `${name} (${mime}, ${size} bytes)\n${text}` });
          continue;
        }
        if (data !== undefined && mime.startsWith('image/')) {
          const token = randomToken();
          appRuntime.sharedFiles.set(token, {
            token,
            name,
            mimeType: mime,
            size,
            data,
            expiresAt: Date.now() + 60 * 60 * 1000,
          });
          content.push({ type: 'text', text: `${name} (${mime}, ${size} bytes) at ${baseUrl()}/s/${token} (expires 1h)` });
          content.push(makeImageContent(base64Encode(data), mime));
          continue;
        }
        if (data !== undefined) {
          const token = randomToken();
          appRuntime.sharedFiles.set(token, {
            token,
            name,
            mimeType: mime,
            size,
            data,
            expiresAt: Date.now() + 60 * 60 * 1000,
          });
          content.push({ type: 'text', text: `${name} (${mime}, ${size} bytes) at ${baseUrl()}/s/${token} (expires 1h)` });
        } else {
          content.push({ type: 'text', text: `${name} (${mime}, ${size} bytes) is no longer available from the sharing app` });
        }
      }
      return { content };
    });

    const shareSchema = schemaObject();
    addProp(shareSchema, 'location_id', str('Storage location id.'), true);
    addProp(shareSchema, 'path', str('File inside the location.'), true);
    this.addTool(handlers, 'share_file_via_web', 'Turns a file of a storage location into a temporary link.', shareSchema, async (args) => {
      const reader = new ArgReader(args);
      const locationId = reader.requireString('location_id');
      const path = reader.requireString('path');
      const full = resolveLocationPath(locationId, path);
      if (!fileIo.accessSync(full)) {
        throw new Error('Action failed: file does not exist');
      }
      const data = readBytesFile(full);
      const limitBytes = Math.min(64 * 1024 * 1024, appRuntime.config.fileSizeLimitMb * 1024 * 1024);
      if (data.byteLength > limitBytes) {
        throw new Error('Action failed: file is too large to share');
      }
      const name = path.substring(path.lastIndexOf('/') + 1);
      const mime = mimeTypeForName(name) ?? 'application/octet-stream';
      const token = randomToken();
      appRuntime.sharedFiles.set(token, {
        token,
        name,
        mimeType: mime,
        size: data.byteLength,
        data,
        expiresAt: Date.now() + 60 * 60 * 1000,
      });
      const url = `${baseUrl()}/s/${token}`;
      const message = `File '${name}' ${mime} (${data.byteLength} bytes) at ${url} (expires 1h). web_fetch can read text/PDF; other types are download-only.`;
      return textContent(`${UNTRUSTED_CONTENT_WARNING}\n${message}`);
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
