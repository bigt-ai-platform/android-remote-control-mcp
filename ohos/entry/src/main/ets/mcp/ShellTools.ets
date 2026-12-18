import {
  addProp,
  ArgReader,
  bool,
  errorResult,
  freeObject,
  integer,
  JsonSchema,
  messageOf,
  schemaObject,
  str,
  toToolSchema,
  ToolHandler,
  untrustedTextResult,
} from './ToolTypes';
import { CallToolResult, ToolDefinition } from '../data/Models';

export class ShellTools {
  register(handlers: Array<ToolHandler>): void {
    this.registerExecTool(handlers, 'shell_exec', false);
    this.registerExecTool(handlers, 'shell_start', true);

    const outputSchema = schemaObject();
    addProp(outputSchema, 'process_id', integer('Process id.'), true);
    addProp(outputSchema, 'offset', integer('Byte offset to read from.', 0), false);
    addProp(outputSchema, 'wait_seconds', integer('Seconds to wait.', 0, 90), false);
    this.addTool(handlers, 'shell_output', 'Returns the output and state of a shell process.', outputSchema, async (args) => {
      const reader = new ArgReader(args);
      reader.requireInt('process_id');
      reader.optionalInt('offset', 0);
      reader.optionalInt('wait_seconds', 0);
      throw new Error('Permission denied: shell process execution is not supported on HarmonyOS');
    });

    const killSchema = schemaObject();
    addProp(killSchema, 'process_id', integer('Process id.'), true);
    this.addTool(handlers, 'shell_kill', 'Stops a shell process.', killSchema, async (args) => {
      const reader = new ArgReader(args);
      reader.requireInt('process_id');
      throw new Error('Permission denied: shell process execution is not supported on HarmonyOS');
    });

    this.addTool(handlers, 'shell_list', 'Lists the running and kept finished shell processes.', schemaObject(), async () => {
      return untrustedTextResult('{"processes":[]}');
    });
  }

  private registerExecTool(handlers: Array<ToolHandler>, name: string, start: boolean): void {
    const schema = schemaObject();
    addProp(schema, 'command', str('Shell command.'), true);
    addProp(schema, 'workdir', str('Absolute working folder.'), false);
    addProp(schema, 'envs', freeObject('Environment variables.'), false);
    addProp(schema, 'elevated', bool('Whether elevation is requested.'), false);
    addProp(schema, 'justification', str('Why elevation is needed.'), false);
    if (start) {
      addProp(schema, 'timeout_minutes', integer('Background timeout in minutes.', 1, 120), false);
    }
    const description = start ? 'Starts a shell command in the background.' : 'Runs a shell command and waits for it to finish.';
    this.addTool(handlers, name, description, schema, async (args) => {
      const reader = new ArgReader(args);
      reader.requireString('command');
      const workdir = reader.optionalString('workdir', '');
      if (workdir.length > 0 && !workdir.startsWith('/')) {
        throw new Error('workdir: must be an absolute path');
      }
      reader.optionalObject('envs');
      const elevated = reader.optionalBool('elevated', false);
      if (elevated) {
        reader.requireString('justification');
      }
      throw new Error('Permission denied: shell command execution is not supported on HarmonyOS');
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
