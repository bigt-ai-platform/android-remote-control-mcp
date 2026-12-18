import { appManager, bundleManager, Want } from '@kit.AbilityKit';
import {
  addProp,
  ArgReader,
  bool,
  errorResult,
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
import { appRuntime } from '../data/AppRuntime';

interface AppInfoJson {
  package_id: string;
  name: string;
  version_name: string;
  version_code: number;
  is_system: boolean;
}

export class AppTools {
  register(handlers: Array<ToolHandler>): void {
    const openSchema = schemaObject();
    addProp(openSchema, 'package_id', str('Package id of the app.'), true);
    this.addTool(handlers, 'open_app', 'Launches an installed app that has a launchable activity.', openSchema, async (args) => {
      const reader = new ArgReader(args);
      const packageId = reader.requireString('package_id');
      try {
        const want: Want = {
          bundleName: packageId,
          action: 'ohos.want.action.home',
          entities: ['entity.system.home'],
        };
        const context = appRuntime.requireContext();
        await context.startAbility(want);
        return textContent(`Application '${packageId}' launched successfully.`);
      } catch (error) {
        throw new Error(`Action failed: Application '${packageId}' could not be launched (${messageOf(error as Object)})`);
      }
    });

    const listSchema = schemaObject();
    addProp(listSchema, 'filter', str('App filter.', ['all', 'user', 'system']), false);
    addProp(listSchema, 'name_query', str('Part of the app name, matched ignoring case.'), false);
    this.addTool(handlers, 'list_apps', 'Lists the installed apps with package id, name, version and system flag.', listSchema, async (args) => {
      const reader = new ArgReader(args);
      const filter = reader.optionalString('filter', 'all');
      if (filter !== 'all' && filter !== 'user' && filter !== 'system') {
        throw new Error('filter: must be all, user or system');
      }
      const query = reader.optionalString('name_query', '').toLowerCase();
      try {
        const flags = bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT |
          bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION;
        const bundles = await bundleManager.getInstalledBundleList(flags);
        const apps: Array<AppInfoJson> = [];
        for (let i = 0; i < bundles.length; i++) {
          const bundle = bundles[i];
          const isSystem = bundle.appInfo !== undefined && bundle.appInfo.systemApp;
          if (filter === 'user' && isSystem) continue;
          if (filter === 'system' && !isSystem) continue;
          let label = bundle.name;
          try {
            if (bundle.appInfo !== undefined && bundle.appInfo.label !== undefined) {
              label = bundle.appInfo.label;
            }
          } catch (error) {
            label = bundle.name;
          }
          if (query.length > 0 && !label.toLowerCase().includes(query)) {
            continue;
          }
          apps.push({
            package_id: bundle.name,
            name: label,
            version_name: bundle.versionName,
            version_code: bundle.versionCode,
            is_system: isSystem,
          });
        }
        return untrustedTextResult(JSON.stringify(apps));
      } catch (error) {
        const msg = messageOf(error as Object);
        if (msg.toLowerCase().includes('permission') || msg.includes('201')) {
          throw new Error('Permission denied: listing all installed apps requires system permission on HarmonyOS');
        }
        throw new Error(`Action failed: the installed apps could not be read (${msg})`);
      }
    });

    const closeSchema = schemaObject();
    addProp(closeSchema, 'package_id', str('Package id of the app.'), true);
    this.addTool(handlers, 'close_app', 'Stops the process of a background app.', closeSchema, async (args) => {
      const reader = new ArgReader(args);
      const packageId = reader.requireString('package_id');
      try {
        await appManager.killProcessesByBundleName(packageId, false);
      } catch (error) {
        const msg = messageOf(error as Object);
        if (msg.toLowerCase().includes('permission') || msg.includes('201')) {
          throw new Error(`Action failed: application '${packageId}' could not be stopped: permission denied`);
        }
        throw new Error(`Action failed: application '${packageId}' could not be stopped (${msg})`);
      }
      return textContent(`Kill signal sent for application '${packageId}'. Note: this only affects background processes.`);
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
