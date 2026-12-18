import { notificationManager } from '@kit.NotificationKit';
import {
  addProp,
  ArgReader,
  errorResult,
  integer,
  JsonSchema,
  messageOf,
  schemaObject,
  str,
  textContent,
  toToolSchema,
  ToolHandler,
  untrustedTextResult,
} from './ToolTypes';
import { CallToolResult, ToolDefinition } from '../data/Models';

interface NotificationActionJson {
  action_id: string;
  title: string;
  accepts_text: boolean;
}

interface NotificationJson {
  notification_id: string;
  package_name: string;
  app_name: string;
  title: string;
  text: string;
  big_text: string | null;
  sub_text: string | null;
  timestamp: number;
  is_ongoing: boolean;
  is_clearable: boolean;
  category: string | null;
  group_key: string | null;
  actions: Array<NotificationActionJson>;
}

class ActionRef {
  notificationId: number;
  actionIndex: number;

  constructor(notificationId: number, actionIndex: number) {
    this.notificationId = notificationId;
    this.actionIndex = actionIndex;
  }
}

function shortId(seed: string): string {
  let h1 = 0x811c9dc5;
  for (let i = 0; i < seed.length; i++) {
    h1 = (h1 ^ seed.charCodeAt(i)) >>> 0;
    h1 = Math.imul(h1, 0x01000193) >>> 0;
  }
  return h1.toString(16).padStart(6, '0').slice(0, 6);
}

export class NotificationTools {
  private readonly knownNotifications: Map<number, notificationManager.NotificationRequest> = new Map();
  private readonly notificationIds: Map<string, number> = new Map();
  private readonly actionRefs: Map<string, ActionRef> = new Map();

  register(handlers: Array<ToolHandler>): void {
    const listSchema = schemaObject();
    addProp(listSchema, 'package_name', str('Lists only notifications of this app.'), false);
    addProp(listSchema, 'limit', integer('Highest number of notifications to return.', 1), false);
    this.addTool(handlers, 'notification_list', 'Lists the active notifications.', listSchema, async (args) => {
      const reader = new ArgReader(args);
      const packageName = reader.optionalString('package_name', '');
      const limit = reader.has('limit') ? reader.requireInt('limit') : -1;
      if (limit !== -1 && limit <= 0) {
        throw new Error('limit: must be greater than 0');
      }
      this.knownNotifications.clear();
      this.notificationIds.clear();
      this.actionRefs.clear();
      let requests: Array<notificationManager.NotificationRequest>;
      try {
        requests = await notificationManager.getActiveNotifications();
      } catch (error) {
        throw new Error(`Action failed: notifications could not be read (${messageOf(error as Object)})`);
      }
      const notifications: Array<NotificationJson> = [];
      const ownPackage = 'com.danielealbano.androidremotecontrolmcp';
      for (let i = 0; i < requests.length; i++) {
        const request = requests[i];
        const id = request.id ?? i;
        const notificationId = shortId(`${id}:${request.label ?? ''}`);
        this.knownNotifications.set(id, request);
        this.notificationIds.set(notificationId, id);
        const normal = request.content.normal;
        const longText = request.content.longText;
        const title = normal !== undefined ? normal.title : '';
        const text = normal !== undefined ? normal.text : '';
        const appName = ownPackage;
        if (packageName.length > 0 && ownPackage !== packageName) {
          continue;
        }
        const actions: Array<NotificationActionJson> = [];
        const buttons = request.actionButtons ?? [];
        for (let b = 0; b < buttons.length; b++) {
          const actionId = shortId(`${id}:${request.label ?? ''}:${b}`);
          this.actionRefs.set(actionId, new ActionRef(id, b));
          actions.push({
            action_id: actionId,
            title: buttons[b].title,
            accepts_text: buttons[b].userInput !== undefined,
          });
        }
        notifications.push({
          notification_id: notificationId,
          package_name: ownPackage,
          app_name: appName,
          title,
          text,
          big_text: longText !== undefined ? longText.longText : null,
          sub_text: normal !== undefined && normal.additionalText !== undefined ? normal.additionalText : null,
          timestamp: request.deliveryTime ?? 0,
          is_ongoing: request.isOngoing ?? false,
          is_clearable: !(request.isUnremovable ?? false),
          category: null,
          group_key: request.groupName ?? null,
          actions,
        });
        if (limit !== -1 && notifications.length >= limit) {
          break;
        }
      }
      return untrustedTextResult(JSON.stringify({ notifications, count: notifications.length }));
    });

    const openSchema = schemaObject();
    addProp(openSchema, 'notification_id', str('Notification id.'), true);
    this.addTool(handlers, 'notification_open', 'Opens a notification.', openSchema, async (args) => {
      const reader = new ArgReader(args);
      reader.requireString('notification_id');
      throw new Error('Action failed: opening notifications from the notification center is not supported on HarmonyOS');
    });

    const dismissSchema = schemaObject();
    addProp(dismissSchema, 'notification_id', str('Notification id.'), true);
    this.addTool(handlers, 'notification_dismiss', 'Removes a notification.', dismissSchema, async (args) => {
      const reader = new ArgReader(args);
      const id = reader.requireString('notification_id');
      const numeric = this.notificationIds.get(id);
      if (numeric === undefined) {
        throw new Error('Action failed: the notification no longer exists');
      }
      try {
        await notificationManager.cancel(numeric);
      } catch (error) {
        throw new Error(`Action failed: notification could not be dismissed (${messageOf(error as Object)})`);
      }
      return textContent('Notification dismissed');
    });

    const snoozeSchema = schemaObject();
    addProp(snoozeSchema, 'notification_id', str('Notification id.'), true);
    addProp(snoozeSchema, 'duration_ms', integer('Snooze duration in milliseconds.', 1, 604800000), true);
    this.addTool(handlers, 'notification_snooze', 'Hides a notification for a duration.', snoozeSchema, async (args) => {
      const reader = new ArgReader(args);
      reader.requireString('notification_id');
      const duration = reader.requireInt('duration_ms');
      if (duration <= 0 || duration > 604800000) {
        throw new Error('duration_ms: must be between 1 and 604800000');
      }
      throw new Error('Action failed: notification snoozing is not supported on HarmonyOS');
    });

    const actionSchema = schemaObject();
    addProp(actionSchema, 'action_id', str('Action id.'), true);
    this.addTool(handlers, 'notification_action', 'Presses a button of a notification.', actionSchema, async (args) => {
      const reader = new ArgReader(args);
      const id = reader.requireString('action_id');
      if (!this.actionRefs.has(id)) {
        throw new Error('Action failed: the notification button no longer exists');
      }
      throw new Error('Action failed: notification actions are not supported on HarmonyOS');
    });

    const replySchema = schemaObject();
    addProp(replySchema, 'action_id', str('Action id.'), true);
    addProp(replySchema, 'text', str('Reply text.'), true);
    this.addTool(handlers, 'notification_reply', 'Sends text through a notification reply button.', replySchema, async (args) => {
      const reader = new ArgReader(args);
      const id = reader.requireString('action_id');
      reader.requireString('text');
      if (!this.actionRefs.has(id)) {
        throw new Error('Action failed: the notification button no longer exists');
      }
      throw new Error('Action failed: notification replies are not supported on HarmonyOS');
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
