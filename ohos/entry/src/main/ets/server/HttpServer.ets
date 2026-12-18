import { socket } from '@kit.NetworkKit';
import { util } from '@kit.ArkTS';
import { ParsedHttpRequest, ParsedHttpResponse } from '../data/Models';

export type HttpHandler = (request: ParsedHttpRequest) => Promise<ParsedHttpResponse>;

export interface HttpServerOptions {
  https: boolean;
  certificatePem: string;
  privateKeyPem: string;
  log?: (message: string) => void;
}

interface ConnectionAdapter {
  sendText(text: string): Promise<void>;
  sendBinary(data: ArrayBuffer): Promise<void>;
  close(): Promise<void>;
  onMessage(callback: (chunk: Uint8Array) => void): void;
  onError(callback: () => void): void;
}

class TcpConnectionAdapter implements ConnectionAdapter {
  private readonly connection: socket.TCPSocketConnection;

  constructor(connection: socket.TCPSocketConnection) {
    this.connection = connection;
  }

  async sendText(text: string): Promise<void> {
    await this.connection.send({ data: text, encoding: 'UTF-8' });
  }

  async sendBinary(data: ArrayBuffer): Promise<void> {
    await this.connection.send({ data });
  }

  async close(): Promise<void> {
    await this.connection.close();
  }

  onMessage(callback: (chunk: Uint8Array) => void): void {
    this.connection.on('message', (info: socket.SocketMessageInfo) => {
      callback(new Uint8Array(info.message));
    });
  }

  onError(callback: () => void): void {
    this.connection.on('error', (error: Object) => {
      callback();
    });
  }
}

class TlsConnectionAdapter implements ConnectionAdapter {
  private readonly connection: socket.TLSSocketConnection;

  constructor(connection: socket.TLSSocketConnection) {
    this.connection = connection;
  }

  async sendText(text: string): Promise<void> {
    await this.connection.send(text);
  }

  async sendBinary(data: ArrayBuffer): Promise<void> {
    await this.connection.send(data);
  }

  async close(): Promise<void> {
    await this.connection.close();
  }

  onMessage(callback: (chunk: Uint8Array) => void): void {
    this.connection.on('message', (info: socket.SocketMessageInfo) => {
      callback(new Uint8Array(info.message));
    });
  }

  onError(callback: () => void): void {
    this.connection.on('error', (error: Object) => {
      callback();
    });
  }
}

export class HttpServer {
  private tcpServer?: socket.TCPSocketServer;
  private tlsServer?: socket.TLSSocketServer;
  private readonly decoder = util.TextDecoder.create('utf-8');
  private readonly host: string;
  private readonly port: number;
  private readonly handler: HttpHandler;
  private readonly options: HttpServerOptions;
  private activeConnections: Array<ConnectionAdapter> = [];

  private trace(message: string): void {
    if (this.options.log !== undefined) {
      this.options.log(message);
    }
  }

  constructor(host: string, port: number, handler: HttpHandler, options?: HttpServerOptions) {
    this.host = host;
    this.port = port;
    this.handler = handler;
    this.options = options ?? { https: false, certificatePem: '', privateKeyPem: '' };
  }

  isHttps(): boolean {
    return this.options.https;
  }

  async start(): Promise<void> {
    if (this.options.https) {
      await this.startTls();
      return;
    }
    this.tcpServer = socket.constructTCPSocketServerInstance();
    this.tcpServer.on('connect', (connection: socket.TCPSocketConnection) => {
      this.accept(new TcpConnectionAdapter(connection));
    });
    this.tcpServer.on('error', () => {});
    await this.tcpServer.listen({ address: this.host, port: this.port, family: 1 });
  }

  private async startTls(): Promise<void> {
    if (this.options.certificatePem.length === 0 || this.options.privateKeyPem.length === 0) {
      throw new Error('HTTPS requires a certificate and a private key');
    }
    this.tlsServer = socket.constructTLSSocketServerInstance();
    const connectOptions: socket.TLSConnectOptions = {
      address: { address: this.host, port: this.port, family: 1 },
      secureOptions: {
        cert: `${this.options.certificatePem}\n`,
        key: `${this.options.privateKeyPem}\n`,
        ca: [`${this.options.certificatePem}\n`],
        protocols: socket.Protocol.TLSv12,
        useRemoteCipherPrefer: true,
      },
      ALPNProtocols: ['http/1.1'],
    };
    await this.tlsServer.listen(connectOptions);
    this.tlsServer.on('connect', (connection: socket.TLSSocketConnection) => {
      this.accept(new TlsConnectionAdapter(connection));
    });
    this.tlsServer.on('error', (error: Object) => {
      this.trace(`TLS server error: ${JSON.stringify(error)}`);
    });
  }

  async stop(): Promise<void> {
    for (let i = 0; i < this.activeConnections.length; i++) {
      try {
        await this.activeConnections[i].close();
      } catch (error) {
        // Connection already closed.
      }
    }
    this.activeConnections = [];
    if (this.tcpServer !== undefined) {
      try {
        await this.tcpServer.close();
      } catch (error) {
        // Server already closed.
      }
      this.tcpServer = undefined;
    }
    if (this.tlsServer !== undefined) {
      try {
        await this.tlsServer.close();
      } catch (error) {
        // Server already closed.
      }
      this.tlsServer = undefined;
    }
  }

  private accept(connection: ConnectionAdapter): void {
    this.activeConnections.push(connection);
    let raw = new Uint8Array(0);
    let handling = false;
    connection.onMessage((chunk: Uint8Array) => {
      if (handling) {
        return;
      }
      const merged = new Uint8Array(raw.byteLength + chunk.byteLength);
      merged.set(raw, 0);
      merged.set(chunk, raw.byteLength);
      raw = merged;
      const request = this.parseRequest(raw);
      if (request === undefined) {
        return;
      }
      handling = true;
      this.handle(connection, request);
    });
    connection.onError(() => {
      const index = this.activeConnections.indexOf(connection);
      if (index >= 0) {
        this.activeConnections.splice(index, 1);
      }
    });
  }

  private async handle(connection: ConnectionAdapter, request: ParsedHttpRequest): Promise<void> {
    let response: ParsedHttpResponse;
    try {
      response = await this.handler(request);
    } catch (error) {
      response = {
        status: 500,
        reason: 'Internal Server Error',
        contentType: 'application/json',
        body: '{"error":"internal_error"}',
      };
    }
    try {
      if (response.binaryBody !== undefined) {
        const payload = this.serializeBinaryResponse(response);
        await connection.sendBinary(payload);
      } else {
        const payload = this.serializeResponse(response);
        await connection.sendText(payload);
      }
    } catch (error) {
      // Connection closed by the peer; nothing else to clean up.
    }
    try {
      await connection.close();
    } catch (error) {
      // Already closed.
    }
    const index = this.activeConnections.indexOf(connection);
    if (index >= 0) {
      this.activeConnections.splice(index, 1);
    }
  }

  private parseRequest(raw: Uint8Array): ParsedHttpRequest | undefined {
    const headerEnd = this.findHeaderEnd(raw);
    if (headerEnd < 0) {
      return undefined;
    }
    const head = this.decoder.decodeToString(raw.slice(0, headerEnd));
    const lines = head.split('\r\n');
    if (lines.length === 0) {
      return undefined;
    }
    const requestLine = lines[0].split(' ');
    if (requestLine.length < 2) {
      return undefined;
    }
    const headers: Record<string, string> = {};
    for (let i = 1; i < lines.length; i++) {
      const line = lines[i];
      const colon = line.indexOf(':');
      if (colon > 0) {
        headers[line.substring(0, colon).trim().toLowerCase()] = line.substring(colon + 1).trim();
      }
    }
    const bodyStart = headerEnd + 4;
    let body = '';
    const transferEncoding = headers['transfer-encoding'] ?? '';
    if (transferEncoding.toLowerCase().includes('chunked')) {
      const decoded = this.decodeChunked(raw.slice(bodyStart));
      if (decoded === undefined) {
        return undefined;
      }
      body = decoded;
    } else {
      const contentLengthText = headers['content-length'] ?? '0';
      const contentLength = Number.parseInt(contentLengthText, 10);
      if (!Number.isFinite(contentLength) || contentLength < 0) {
        return undefined;
      }
      if (raw.byteLength < bodyStart + contentLength) {
        return undefined;
      }
      body = contentLength === 0
        ? ''
        : this.decoder.decodeToString(raw.slice(bodyStart, bodyStart + contentLength));
    }
    return {
      method: requestLine[0],
      path: requestLine[1],
      headers,
      body,
    };
  }

  private decodeChunked(data: Uint8Array): string | undefined {
    const chunks: Array<Uint8Array> = [];
    let offset = 0;
    while (true) {
      let lineEnd = -1;
      for (let i = offset; i + 1 < data.byteLength; i++) {
        if (data[i] === 13 && data[i + 1] === 10) {
          lineEnd = i;
          break;
        }
      }
      if (lineEnd < 0) {
        return undefined;
      }
      const sizeLine = this.decoder.decodeToString(data.slice(offset, lineEnd)).split(';')[0].trim();
      const size = Number.parseInt(sizeLine, 16);
      if (!Number.isFinite(size) || size < 0) {
        return undefined;
      }
      offset = lineEnd + 2;
      if (size === 0) {
        return this.decoder.decodeToString(this.concatChunks(chunks));
      }
      if (data.byteLength < offset + size + 2) {
        return undefined;
      }
      chunks.push(data.slice(offset, offset + size));
      offset += size + 2;
    }
  }

  private concatChunks(chunks: Array<Uint8Array>): Uint8Array {
    let length = 0;
    for (let i = 0; i < chunks.length; i++) {
      length += chunks[i].byteLength;
    }
    const result = new Uint8Array(length);
    let offset = 0;
    for (let i = 0; i < chunks.length; i++) {
      result.set(chunks[i], offset);
      offset += chunks[i].byteLength;
    }
    return result;
  }

  private findHeaderEnd(raw: Uint8Array): number {
    for (let i = 0; i + 3 < raw.byteLength; i++) {
      if (raw[i] === 13 && raw[i + 1] === 10 && raw[i + 2] === 13 && raw[i + 3] === 10) {
        return i;
      }
    }
    return -1;
  }

  private buildHeaders(response: ParsedHttpResponse, bodyLength: number): string {
    let headers = `HTTP/1.1 ${response.status} ${response.reason}\r\n` +
      `Content-Type: ${response.contentType}\r\n` +
      `Content-Length: ${bodyLength}\r\n`;
    if (response.allow !== undefined) {
      headers += `Allow: ${response.allow}\r\n`;
    }
    if (response.extraHeaders !== undefined) {
      const keys = Object.keys(response.extraHeaders);
      for (let i = 0; i < keys.length; i++) {
        headers += `${keys[i]}: ${response.extraHeaders[keys[i]]}\r\n`;
      }
    }
    headers += 'Access-Control-Allow-Origin: *\r\n' +
      'Access-Control-Allow-Headers: Authorization, Content-Type, Mcp-Session-Id, MCP-Protocol-Version\r\n' +
      'Access-Control-Expose-Headers: Mcp-Session-Id, WWW-Authenticate\r\n' +
      'Access-Control-Allow-Methods: GET, POST, DELETE, OPTIONS\r\n' +
      'Connection: close\r\n\r\n';
    return headers;
  }

  private serializeResponse(response: ParsedHttpResponse): string {
    const bodyLength = response.body.length === 0
      ? 0
      : new util.TextEncoder().encodeInto(response.body).byteLength;
    return this.buildHeaders(response, bodyLength) + response.body;
  }

  private serializeBinaryResponse(response: ParsedHttpResponse): ArrayBuffer {
    const body = response.binaryBody ?? new ArrayBuffer(0);
    const header = this.buildHeaders(response, body.byteLength);
    const headerBytes = new util.TextEncoder().encodeInto(header);
    const result = new ArrayBuffer(headerBytes.byteLength + body.byteLength);
    const view = new Uint8Array(result);
    view.set(headerBytes, 0);
    view.set(new Uint8Array(body), headerBytes.byteLength);
    return result;
  }
}
