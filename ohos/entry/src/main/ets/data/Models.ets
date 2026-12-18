export interface CallToolResult {
  content: Array<ToolContent>;
  isError?: boolean;
}

export interface ToolContent {
  type: string;
  text?: string;
  data?: string;
  mimeType?: string;
}

export class SchemaProperty {
  type: string;
  items?: SchemaProperty;

  constructor(type: string, items?: SchemaProperty) {
    this.type = type;
    this.items = items;
  }
}

export class ToolSchema {
  type: string = 'object';
  properties: Record<string, SchemaProperty>;
  required: Array<string>;

  constructor(properties: Record<string, SchemaProperty>, required: Array<string>) {
    this.properties = properties;
    this.required = required;
  }
}

export class ToolDefinition {
  name: string;
  description: string;
  inputSchema: ToolSchema;

  constructor(name: string, description: string, inputSchema: ToolSchema) {
    this.name = name;
    this.description = description;
    this.inputSchema = inputSchema;
  }
}

export interface JsonRpcError {
  code: number;
  message: string;
}

export interface EmptyCapabilities {
}

export interface ServerInfo {
  name: string;
  version: string;
}

export interface InitializeResult {
  protocolVersion: string;
  capabilities: EmptyCapabilities;
  serverInfo: ServerInfo;
}

export interface JsonRpcResultResponse {
  jsonrpc: string;
  id: Object | null;
  result: Object;
}

export interface JsonRpcErrorResponse {
  jsonrpc: string;
  id: Object | null;
  error: JsonRpcError;
}

export interface ToolsListResult {
  tools: Array<ToolDefinition>;
}

export interface HealthResponse {
  status: string;
  version: string;
}

export interface ErrorMessageResponse {
  error: string;
  message?: string;
}

export interface AppSnapshot {
  running: boolean;
  status: string;
  host: string;
  port: number;
  token: string;
  logs: Array<string>;
  config: import('./ServerConfig').ServerConfig;
}

export interface ParsedHttpRequest {
  method: string;
  path: string;
  headers: Record<string, string>;
  body: string;
}

export interface ParsedHttpResponse {
  status: number;
  reason: string;
  contentType: string;
  body: string;
  binaryBody?: ArrayBuffer;
  allow?: string;
  extraHeaders?: Record<string, string>;
}
