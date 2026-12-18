import { CallToolResult, ToolContent, ToolDefinition } from '../data/Models';
import { appRuntime } from '../data/AppRuntime';
import { privacyService } from '../privacy/PrivacyService';
import { ToolHandler } from './ToolTypes';
import { AccessibilityTools } from './AccessibilityTools';
import { FileTools } from './FileTools';
import { AppTools } from './AppTools';
import { IntentTools } from './IntentTools';
import { LocationTools } from './LocationTools';
import { SharingTools } from './SharingTools';
import { ShellTools } from './ShellTools';
import { NotificationTools } from './NotificationTools';
import { CameraTools } from './CameraTools';
import { ContactTools } from './ContactTools';
import { CallTools } from './CallTools';
import { CalendarTools } from './CalendarTools';

export class McpTools {
  private readonly tools: Array<ToolHandler> = [];

  constructor() {
    new AccessibilityTools().register(this.tools);
    new FileTools().register(this.tools);
    new AppTools().register(this.tools);
    new IntentTools().register(this.tools);
    new LocationTools().register(this.tools);
    new SharingTools().register(this.tools);
    new ShellTools().register(this.tools);
    new NotificationTools().register(this.tools);
    new CameraTools().register(this.tools);
    new ContactTools().register(this.tools);
    new CallTools().register(this.tools);
    new CalendarTools().register(this.tools);
  }

  register(handlers: Array<ToolHandler>): void {
    for (let i = 0; i < handlers.length; i++) {
      this.tools.push(handlers[i]);
    }
  }

  allNames(): Array<string> {
    const names: Array<string> = [];
    for (let i = 0; i < this.tools.length; i++) {
      names.push(this.tools[i].definition.name);
    }
    return names;
  }

  list(prefix: string): Array<ToolDefinition> {
    const disabled = appRuntime.config.disabledTools;
    const result: Array<ToolDefinition> = [];
    for (let i = 0; i < this.tools.length; i++) {
      const tool = this.tools[i];
      if (disabled.includes(tool.definition.name)) {
        continue;
      }
      result.push(new ToolDefinition(
        `${prefix}${tool.definition.name}`,
        tool.definition.description,
        tool.definition.inputSchema,
      ));
    }
    return result;
  }

  async call(name: string, args: Record<string, Object>): Promise<CallToolResult> {
    if (appRuntime.config.disabledTools.includes(name)) {
      throw new Error(`Permission denied: tool '${name}' is disabled in the app settings`);
    }
    let tool: ToolHandler | undefined = undefined;
    for (let i = 0; i < this.tools.length; i++) {
      if (this.tools[i].definition.name === name) {
        tool = this.tools[i];
        break;
      }
    }
    if (tool === undefined) {
      throw new Error(`Unknown tool: ${name}`);
    }
    const effectiveArgs = privacyService.substituteArguments(args);
    const result = await tool.handler(effectiveArgs);
    return this.redactResult(result);
  }

  private redactResult(result: CallToolResult): CallToolResult {
    if (!appRuntime.config.privacy.enabled || result.content === undefined) {
      return result;
    }
    const content: Array<ToolContent> = [];
    for (let i = 0; i < result.content.length; i++) {
      const item = result.content[i];
      if (item.type === 'text' && item.text !== undefined) {
        content.push({ type: 'text', text: privacyService.redactText(item.text) });
      } else {
        content.push(item);
      }
    }
    return { content, isError: result.isError };
  }
}
