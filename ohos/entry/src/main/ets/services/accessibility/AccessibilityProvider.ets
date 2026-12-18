import { AccessibilityExtensionAbility } from '@kit.AccessibilityKit';

/**
 * Holds the process-local AccessibilityExtensionAbility instance registered by the
 * system when the user enables the app's accessibility service.
 */
class AccessibilityProviderImpl {
  private ability?: AccessibilityExtensionAbility;

  setInstance(ability: AccessibilityExtensionAbility | null): void {
    this.ability = ability ?? undefined;
  }

  instance(): AccessibilityExtensionAbility | undefined {
    return this.ability;
  }

  isReady(): boolean {
    return this.ability !== undefined;
  }
}

export const accessibilityProvider: AccessibilityProviderImpl = new AccessibilityProviderImpl();
