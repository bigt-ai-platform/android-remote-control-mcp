import { preferences } from '@kit.ArkData';
import { fileIo } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { parseServerConfig, ServerConfig } from './ServerConfig';

const STORE_NAME = 'mcp_harmony_settings';
const CONFIG_FILE = 'server_config.json';

export interface StoredSettings {
  token: string;
  port: number;
}

export class SettingsStore {
  private prefs?: preferences.Preferences;
  private configPath = '';

  async loadConfig(context: common.UIAbilityContext): Promise<ServerConfig> {
    this.prefs = await preferences.getPreferences(context, STORE_NAME);
    this.configPath = `${context.filesDir}/${CONFIG_FILE}`;
    let raw = '';
    try {
      if (fileIo.accessSync(this.configPath)) {
        raw = fileIo.readTextSync(this.configPath);
      }
    } catch (error) {
      raw = '';
    }
    if (raw.length === 0) {
      const config = parseServerConfig('');
      const legacyToken = await this.prefs.get('token', '');
      const legacyPort = await this.prefs.get('port', 0);
      if (typeof legacyToken === 'string' && legacyToken.length > 0) {
        config.bearerToken = legacyToken;
      }
      if (typeof legacyPort === 'number' && legacyPort >= 1 && legacyPort <= 65535) {
        config.port = legacyPort as number;
      }
      if (config.bearerToken.length === 0) {
        config.bearerToken = util.generateRandomUUID(true);
      }
      await this.saveConfig(context, config);
      return config;
    }
    const config = parseServerConfig(raw);
    if (config.bearerToken.length === 0) {
      config.bearerToken = util.generateRandomUUID(true);
      await this.saveConfig(context, config);
    }
    return config;
  }

  async saveConfig(context: common.UIAbilityContext, config: ServerConfig): Promise<void> {
    const path = this.configPath.length > 0 ? this.configPath : `${context.filesDir}/${CONFIG_FILE}`;
    this.configPath = path;
    const file = fileIo.openSync(path, fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
    try {
      fileIo.writeSync(file.fd, JSON.stringify(config));
    } finally {
      fileIo.closeSync(file);
    }
    if (this.prefs === undefined) {
      this.prefs = await preferences.getPreferences(context, STORE_NAME);
    }
    await this.prefs.put('token', config.bearerToken);
    await this.prefs.put('port', config.port);
    await this.prefs.flush();
  }
}
