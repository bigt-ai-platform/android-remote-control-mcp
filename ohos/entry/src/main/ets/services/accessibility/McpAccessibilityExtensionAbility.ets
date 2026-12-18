import { AccessibilityExtensionAbility } from '@kit.AccessibilityKit';
import { accessibilityProvider } from './AccessibilityProvider';
import { AccessibilityRpcServer } from './AccessibilityRpcServer';

export default class McpAccessibilityExtensionAbility extends AccessibilityExtensionAbility {
  private server?: AccessibilityRpcServer;

  onConnect(): void {
    accessibilityProvider.setInstance(this);
    this.server = new AccessibilityRpcServer();
    this.server.start().catch((error: Object) => {
      console.error(`Failed to start accessibility RPC server: ${String(error)}`);
    });
  }

  onDisconnect(): void {
    const server = this.server;
    this.server = undefined;
    if (server !== undefined) {
      server.stop().catch(() => {});
    }
    accessibilityProvider.setInstance(null);
  }
}
