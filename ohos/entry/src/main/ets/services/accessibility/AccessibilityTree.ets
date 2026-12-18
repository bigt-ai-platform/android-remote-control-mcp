import {
  AccessibilityElement,
  AccessibilityExtensionAbility,
  ElementAttributeKeys,
  GesturePath,
  GesturePoint,
  Rect,
} from '@kit.AccessibilityKit';
import { accessibilityProvider } from './AccessibilityProvider';
import {
  ActionData,
  BoundsData,
  GesturePathData,
  NodeData,
  ScreenSnapshot,
  WindowData,
} from './AccessibilityModels';

class SetTextParameters {
  setText: string;

  constructor(text: string) {
    this.setText = text;
  }
}

class EmptyParameters {
}

export class AccessibilityTree {
  private readonly liveElements: Map<string, AccessibilityElement> = new Map<string, AccessibilityElement>();
  private nodeCounter: number = 0;

  private requireAbility(): AccessibilityExtensionAbility {
    const ability = accessibilityProvider.instance();
    if (ability === undefined) {
      throw new Error('Accessibility service not enabled. Please enable it in Settings > Accessibility.');
    }
    return ability;
  }

  async captureSnapshot(): Promise<ScreenSnapshot> {
    this.liveElements.clear();
    this.nodeCounter = 0;
    const ability = this.requireAbility();
    const context = ability.context;
    let roots: Array<AccessibilityElement> = [];
    try {
      roots = await context.getWindows(0);
    } catch (error) {
      roots = [];
    }
    if (roots.length === 0) {
      const root = await context.getWindowRootElement(undefined);
      roots = [root];
    }
    const windows: Array<WindowData> = [];
    let maxRight = 0;
    let maxBottom = 0;
    for (let i = 0; i < roots.length; i++) {
      const root = roots[i];
      const windowId = await this.safeNumber(root, 'windowId', i);
      const bundleName = await this.safeString(root, 'bundleName');
      const windowType = await this.safeString(root, 'type');
      const layer = await this.safeNumber(root, 'layer', 0);
      const parsed = await this.parseNode(root, i);
      const focused = await this.hasFocused(parsed);
      const title = await this.safeString(root, 'resourceName');
      const typeName = windowType === 'system' ? 'SYSTEM' : 'APPLICATION';
      windows.push({
        id: windowId,
        type: typeName,
        packageName: bundleName,
        title: title,
        layer: layer,
        focused: focused,
        nodes: [parsed],
      });
      maxRight = Math.max(maxRight, parsed.bounds.right);
      maxBottom = Math.max(maxBottom, parsed.bounds.bottom);
    }
    return { windows, width: maxRight, height: maxBottom };
  }

  private async hasFocused(node: NodeData): Promise<boolean> {
    if (node.focused) {
      return true;
    }
    for (const child of node.children) {
      if (await this.hasFocused(child)) {
        return true;
      }
    }
    return false;
  }

  private async parseNode(element: AccessibilityElement, windowIndex: number): Promise<NodeData> {
    const id = `node_${windowIndex}_${this.nodeCounter++}`;
    this.liveElements.set(id, element);
    const text = await this.safeString(element, 'text');
    const description = await this.safeString(element, 'description');
    const resourceName = await this.safeString(element, 'resourceName');
    const componentType = await this.safeString(element, 'componentType');
    const packageName = await this.safeString(element, 'bundleName');
    const clickable = await this.safeBool(element, 'clickable');
    const longClickable = await this.safeBool(element, 'longClickable');
    const focusable = await this.safeBool(element, 'focusable');
    const scrollable = await this.safeBool(element, 'scrollable');
    const editable = await this.safeBool(element, 'editable');
    const enabled = await this.safeBool(element, 'isEnable', true);
    const visible = await this.safeBool(element, 'isVisible', true);
    const password = await this.safeBool(element, 'isPassword');
    const focused = await this.safeBool(element, 'isFocused');
    const rect = await this.safeRect(element);
    const actions = await this.safeActions(element);
    const childrenElements = await this.safeChildren(element);
    const children: Array<NodeData> = [];
    const node: NodeData = {
      id,
      text,
      description,
      resourceName,
      componentType,
      packageName,
      bounds: rect,
      clickable,
      longClickable,
      focusable,
      scrollable,
      editable,
      enabled,
      visible,
      password,
      focused,
      actions,
      children,
    };
    for (let i = 0; i < childrenElements.length; i++) {
      children.push(await this.parseNode(childrenElements[i], windowIndex));
    }
    return node;
  }

  private async safeString(element: AccessibilityElement, name: ElementAttributeKeys): Promise<string> {
    try {
      const value = await element.attributeValue(name);
      return typeof value === 'string' ? value : '';
    } catch (error) {
      return '';
    }
  }

  private async safeBool(element: AccessibilityElement, name: ElementAttributeKeys, fallback: boolean = false): Promise<boolean> {
    try {
      const value = await element.attributeValue(name);
      return typeof value === 'boolean' ? value : fallback;
    } catch (error) {
      return fallback;
    }
  }

  private async safeNumber(element: AccessibilityElement, name: ElementAttributeKeys, fallback: number): Promise<number> {
    try {
      const value = await element.attributeValue(name);
      return typeof value === 'number' ? value : fallback;
    } catch (error) {
      return fallback;
    }
  }

  private async safeRect(element: AccessibilityElement): Promise<BoundsData> {
    try {
      const rect = await element.attributeValue('rect');
      if (rect === undefined || rect === null) {
        return { left: 0, top: 0, right: 0, bottom: 0 };
      }
      const r = rect as Rect;
      return {
        left: typeof r.left === 'number' ? r.left : 0,
        top: typeof r.top === 'number' ? r.top : 0,
        right: (typeof r.left === 'number' ? r.left : 0) + (typeof r.width === 'number' ? r.width : 0),
        bottom: (typeof r.top === 'number' ? r.top : 0) + (typeof r.height === 'number' ? r.height : 0),
      };
    } catch (error) {
      return { left: 0, top: 0, right: 0, bottom: 0 };
    }
  }

  private async safeActions(element: AccessibilityElement): Promise<Array<ActionData>> {
    try {
      const names = await element.actionNames();
      if (!Array.isArray(names)) {
        return [];
      }
      const result: Array<ActionData> = [];
      for (let i = 0; i < names.length; i++) {
        const name = names[i];
        if (typeof name === 'string' && name.length > 0) {
          result.push({ name, label: name });
        }
      }
      return result;
    } catch (error) {
      return [];
    }
  }

  private async safeChildren(element: AccessibilityElement): Promise<Array<AccessibilityElement>> {
    try {
      const children = await element.attributeValue('children');
      return Array.isArray(children) ? children as Array<AccessibilityElement> : [];
    } catch (error) {
      return [];
    }
  }

  private requireElement(nodeId: string): AccessibilityElement {
    const element = this.liveElements.get(nodeId);
    if (element === undefined) {
      throw new Error(`Node not found: ${nodeId}`);
    }
    return element;
  }

  async clickNode(nodeId: string): Promise<void> {
    const element = this.requireElement(nodeId);
    await element.performAction('click', {});
  }

  async longClickNode(nodeId: string): Promise<void> {
    const element = this.requireElement(nodeId);
    await element.performAction('longClick', {});
  }

  async performNamedAction(nodeId: string, actionName: string): Promise<void> {
    const element = this.requireElement(nodeId);
    await element.performAction(actionName, {});
  }

  async setText(nodeId: string, text: string): Promise<string> {
    const element = this.requireElement(nodeId);
    const parameters = new SetTextParameters(text);
    await element.performAction('setText', parameters as Object);
    try {
      const updated = await element.attributeValue('text');
      return typeof updated === 'string' ? updated : text;
    } catch (error) {
      return text;
    }
  }

  async scrollNode(nodeId: string, direction: string): Promise<void> {
    const element = this.requireElement(nodeId);
    const action = (direction === 'up' || direction === 'left') ? 'scrollBackward' : 'scrollForward';
    await element.performAction(action, {});
  }

  async tap(x: number, y: number): Promise<void> {
    const ability = this.requireAbility();
    const path = new GesturePath(80);
    path.points = [new GesturePoint(x, y)];
    ability.context.injectGestureSync(path);
  }

  async swipe(x1: number, y1: number, x2: number, y2: number, durationMs: number): Promise<void> {
    const ability = this.requireAbility();
    const path = new GesturePath(durationMs);
    path.points = [new GesturePoint(x1, y1), new GesturePoint(x2, y2)];
    ability.context.injectGestureSync(path);
  }

  async customGesture(paths: Array<GesturePathData>): Promise<void> {
    const ability = this.requireAbility();
    if (paths.length === 0) {
      throw new Error('Gesture paths cannot be empty');
    }
    for (let i = 0; i < paths.length; i++) {
      const points = paths[i].points;
      if (points.length < 2) {
        throw new Error('Each gesture path needs at least two points');
      }
      const first = points[0];
      const last = points[points.length - 1];
      const duration = Math.max(1, Math.floor(last.time - first.time));
      const path = new GesturePath(duration);
      const gesturePoints: Array<GesturePoint> = [];
      for (let j = 0; j < points.length; j++) {
        gesturePoints.push(new GesturePoint(points[j].x, points[j].y));
      }
      path.points = gesturePoints;
      ability.context.injectGestureSync(path);
    }
  }

  async globalAction(actionName: string): Promise<void> {
    const ability = this.requireAbility();
    const context = ability.context;
    let root: AccessibilityElement;
    try {
      root = await context.getWindowRootElement(undefined);
    } catch (error) {
      const windows = await context.getWindows(0);
      if (windows.length === 0) {
        throw new Error('No window available for global action');
      }
      root = windows[0];
    }
    const action = this.mapGlobalAction(actionName);
    await root.performAction(action, {});
  }

  private mapGlobalAction(actionName: string): string {
    if (actionName === 'recents') {
      return 'recentTask';
    }
    if (actionName === 'notifications') {
      return 'notificationCenter';
    }
    if (actionName === 'quick_settings') {
      return 'controlCenter';
    }
    return actionName;
  }
}
