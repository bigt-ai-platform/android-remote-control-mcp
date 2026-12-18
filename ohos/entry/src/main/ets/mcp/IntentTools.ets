import { commonEventManager } from '@kit.BasicServicesKit';
import { Want } from '@kit.AbilityKit';
import {
  addProp,
  ArgReader,
  arr,
  errorResult,
  freeObject,
  JsonSchema,
  messageOf,
  schemaObject,
  str,
  textContent,
  toToolSchema,
  ToolHandler,
} from './ToolTypes';
import { CallToolResult, ToolDefinition } from '../data/Models';
import { appRuntime } from '../data/AppRuntime';

const KNOWN_FLAGS: Array<string> = [
  'FLAG_ACTIVITY_NEW_TASK',
  'FLAG_ACTIVITY_CLEAR_TOP',
  'FLAG_ACTIVITY_SINGLE_TOP',
  'FLAG_ACTIVITY_CLEAR_TASK',
  'FLAG_ACTIVITY_NEW_DOCUMENT',
  'FLAG_ACTIVITY_MULTIPLE_TASK',
  'FLAG_ACTIVITY_REORDER_TO_FRONT',
  'FLAG_ACTIVITY_NO_HISTORY',
  'FLAG_ACTIVITY_EXCLUDE_FROM_RECENTS',
  'FLAG_ACTIVITY_FORWARD_RESULT',
  'FLAG_GRANT_READ_URI_PERMISSION',
  'FLAG_GRANT_WRITE_URI_PERMISSION',
  'FLAG_ACTIVITY_BROUGHT_TO_FRONT',
  'FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY',
  'FLAG_ACTIVITY_TASK_ON_HOME',
];

const KNOWN_EXTRA_TYPES: Array<string> = ['string', 'int', 'long', 'float', 'double', 'boolean'];

export class IntentTools {
  register(handlers: Array<ToolHandler>): void {
    const schema = schemaObject();
    addProp(schema, 'type', str('Intent type.', ['activity', 'broadcast', 'service']), true);
    addProp(schema, 'action', str('Intent action.'), false);
    addProp(schema, 'data', str('Data URI.'), false);
    addProp(schema, 'component', str('Target as package/class.'), false);
    addProp(schema, 'package', str('Target package.'), false);
    addProp(schema, 'extras', freeObject('Extras object.'), false);
    addProp(schema, 'extras_types', freeObject('Extras type overrides.'), false);
    addProp(schema, 'flags', arr(str(), 'Intent flags.'), false);
    this.addTool(handlers, 'send_intent', 'Sends an intent that starts an activity, sends a broadcast or starts a service.', schema, async (args) => {
      const reader = new ArgReader(args);
      const type = reader.requireString('type');
      if (type !== 'activity' && type !== 'broadcast' && type !== 'service') {
        throw new Error('type: must be activity, broadcast or service');
      }
      const action = reader.optionalString('action', '');
      const data = reader.optionalString('data', '');
      const component = reader.optionalString('component', '');
      const packageName = reader.optionalString('package', '');
      let bundleName = packageName;
      let abilityName = '';
      if (component.length > 0) {
        const slash = component.indexOf('/');
        if (slash <= 0 || slash >= component.length - 1) {
          throw new Error('component: expected package/class');
        }
        bundleName = component.substring(0, slash);
        abilityName = component.substring(slash + 1);
      }
      const flags = reader.has('flags') ? reader.requireStringArray('flags') : [];
      for (let i = 0; i < flags.length; i++) {
        if (!KNOWN_FLAGS.includes(flags[i])) {
          throw new Error(`flags[${i}]: unknown intent flag`);
        }
      }
      const parameters: Record<string, Object> = {};
      const extras = reader.optionalObject('extras');
      const extraTypes = reader.optionalObject('extras_types');
      if (extraTypes !== undefined) {
        const keys = Object.keys(extraTypes);
        for (let i = 0; i < keys.length; i++) {
          const typeValue = extraTypes[keys[i]];
          if (typeof typeValue !== 'string' || !KNOWN_EXTRA_TYPES.includes(typeValue as string)) {
            throw new Error(`extras_types.${keys[i]}: unknown extra type`);
          }
        }
      }
      if (extras !== undefined) {
        const keys = Object.keys(extras);
        for (let i = 0; i < keys.length; i++) {
          const key = keys[i];
          const value = extras[key];
          const override = extraTypes !== undefined ? extraTypes[key] : undefined;
          parameters[key] = this.convertExtra(key, value, typeof override === 'string' ? override as string : undefined);
        }
      }
      try {
        if (type === 'broadcast') {
          const options: commonEventManager.CommonEventPublishData = { parameters };
          if (bundleName.length > 0) {
            options.bundleName = bundleName;
          }
          await new Promise<void>((resolve, reject) => {
            commonEventManager.publish(action, options, (err: Object) => {
              if (err) {
                reject(new Error(`Action failed: broadcast failed (${messageOf(err)})`));
              } else {
                resolve();
              }
            });
          });
        } else if (type === 'activity') {
          const want: Want = {};
          if (bundleName.length > 0) want.bundleName = bundleName;
          if (abilityName.length > 0) want.abilityName = abilityName;
          if (action.length > 0) want.action = action;
          if (data.length > 0) want.uri = data;
          if (Object.keys(parameters).length > 0) want.parameters = parameters;
          await appRuntime.requireContext().startAbility(want);
        } else {
          throw new Error('Action failed: Android-style services are not supported on HarmonyOS');
        }
      } catch (error) {
        if (error instanceof Error && error.message.startsWith('Action failed:')) {
          throw error;
        }
        throw new Error(`Action failed: intent could not be sent (${messageOf(error as Object)})`);
      }
      return textContent(`Intent sent successfully: type=${type}, action=${action}`);
    });

    const uriSchema = schemaObject();
    addProp(uriSchema, 'uri', str('URI to open.'), true);
    addProp(uriSchema, 'package_name', str('App that must open it.'), false);
    addProp(uriSchema, 'mime_type', str('MIME type of the content.'), false);
    this.addTool(handlers, 'open_uri', 'Opens a URI.', uriSchema, async (args) => {
      const reader = new ArgReader(args);
      const uri = reader.requireString('uri');
      const packageName = reader.optionalString('package_name', '');
      const mimeType = reader.optionalString('mime_type', '');
      try {
        const want: Want = {};
        want.action = 'ohos.want.action.viewData';
        want.uri = uri;
        if (mimeType.length > 0) want.type = mimeType;
        if (packageName.length > 0) want.bundleName = packageName;
        await appRuntime.requireContext().startAbility(want);
      } catch (error) {
        throw new Error(`Action failed: URI could not be opened (${messageOf(error as Object)})`);
      }
      return textContent(`URI opened successfully: ${uri}`);
    });
  }

  private convertExtra(key: string, value: Object, override: string | undefined): Object {
    if (override === undefined) {
      if (typeof value === 'string' || typeof value === 'number' || typeof value === 'boolean') {
        return value;
      }
      if (Array.isArray(value)) {
        const result: Array<string> = [];
        const list = value as Array<Object>;
        for (let i = 0; i < list.length; i++) {
          if (typeof list[i] !== 'string') {
            throw new Error(`extras.${key}: only arrays of strings are supported`);
          }
          result.push(list[i] as string);
        }
        return result;
      }
      throw new Error(`extras.${key}: unsupported extra value`);
    }
    if (override === 'string') {
      if (typeof value !== 'string') throw new Error(`extras.${key}: expected string`);
      return value;
    }
    if (override === 'boolean') {
      if (typeof value !== 'boolean') throw new Error(`extras.${key}: expected boolean`);
      return value;
    }
    if (typeof value !== 'number') {
      throw new Error(`extras.${key}: expected number`);
    }
    if (override === 'int' || override === 'long') {
      if (!Number.isInteger(value)) throw new Error(`extras.${key}: expected integer`);
      return value;
    }
    return value as number;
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
