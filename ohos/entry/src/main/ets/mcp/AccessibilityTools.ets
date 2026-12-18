import { pasteboard, power, screenLock } from '@kit.BasicServicesKit';
import { display } from '@kit.ArkUI';
import {
  addProp,
  ArgReader,
  arr,
  bool,
  errorResult,
  freeObject,
  integer,
  JsonSchema,
  messageOf,
  num,
  objectSchema,
  schemaObject,
  str,
  textContent,
  toToolSchema,
  ToolHandler,
  UNTRUSTED_CONTENT_WARNING,
  untrustedTextAndImagesResult,
  untrustedTextResult,
  makeImageContent,
} from './ToolTypes';
import { CallToolResult, ToolContent, ToolDefinition } from '../data/Models';
import {
  BoundsData,
  GesturePathData,
  GesturePointData,
  NodeData,
  ScreenSnapshot,
  WindowData,
} from '../services/accessibility/AccessibilityModels';
import { accessibilityClient } from '../services/accessibility/AccessibilityClient';
import { screenshotService } from '../services/ScreenshotService';

const SCREENSHOT_ONLY_PAGE1_NOTE = 'note:screenshots are only available on page 1 of a fresh screen read (without cursor)';

interface NodeJson {
  node_id: string;
  text: string | null;
  contentDescription: string | null;
  resourceId: string | null;
  className: string;
  bounds: BoundsData;
  clickable: boolean;
  longClickable: boolean;
  scrollable: boolean;
  editable: boolean;
  enabled: boolean;
  visible: boolean;
  password: boolean;
  actions: Array<string>;
}

class FlatNode {
  node: NodeData;
  depth: number;

  constructor(node: NodeData, depth: number) {
    this.node = node;
    this.depth = depth;
  }
}

interface NodesJson {
  nodes: Array<NodeJson>;
}

interface ResolvedNode {
  snapshot: ScreenSnapshot;
  node: NodeData;
}

class ScreenCache {
  id: string;
  snapshot: ScreenSnapshot;
  includeOffscreen: boolean;
  includeHierarchy: boolean;

  constructor(id: string, snapshot: ScreenSnapshot, includeOffscreen: boolean, includeHierarchy: boolean) {
    this.id = id;
    this.snapshot = snapshot;
    this.includeOffscreen = includeOffscreen;
    this.includeHierarchy = includeHierarchy;
  }
}

function delay(ms: number): Promise<void> {
  return new Promise<void>((resolve) => {
    setTimeout(() => resolve(), ms);
  });
}

function isNodeOnscreen(node: NodeData): boolean {
  if (!node.visible) {
    return false;
  }
  return node.bounds.right > node.bounds.left &&
    node.bounds.bottom > node.bounds.top &&
    node.bounds.right > 0 &&
    node.bounds.bottom > 0;
}

function nodeMatches(node: NodeData, by: string, value: string, exact: boolean): boolean {
  let field = '';
  if (by === 'content_desc') {
    field = node.description;
  } else if (by === 'resource_id') {
    field = node.resourceName;
  } else if (by === 'class_name') {
    field = node.componentType;
  } else {
    field = node.text;
  }
  if (exact) {
    return field === value;
  }
  return field.toLowerCase().includes(value.toLowerCase());
}

function compactNode(node: NodeData): boolean {
  if (node.text.length > 0 || node.description.length > 0 || node.resourceName.length > 0) {
    return true;
  }
  if (node.clickable || node.longClickable || node.scrollable || node.editable) {
    return true;
  }
  return node.actions.length > 0;
}

function truncate(value: string, max: number): string {
  if (value.length > max) {
    return `${value.substring(0, max)}...truncated`;
  }
  return value;
}

function actionLabels(node: NodeData): Array<string> {
  const labels: Array<string> = [];
  for (let i = 0; i < node.actions.length; i++) {
    const label = node.actions[i].label.length > 0 ? node.actions[i].label : node.actions[i].name;
    if (label.length > 0) {
      labels.push(label);
    }
  }
  return labels;
}

function toNodeJson(node: NodeData): NodeJson {
  return {
    node_id: node.id,
    text: node.text.length > 0 ? node.text : null,
    contentDescription: node.description.length > 0 ? node.description : null,
    resourceId: node.resourceName.length > 0 ? node.resourceName : null,
    className: node.componentType.length > 0 ? node.componentType : '-',
    bounds: node.bounds,
    clickable: node.clickable,
    longClickable: node.longClickable,
    scrollable: node.scrollable,
    editable: node.editable,
    enabled: node.enabled,
    visible: isNodeOnscreen(node),
    password: node.password,
    actions: actionLabels(node),
  };
}

export class AccessibilityTools {
  private lastSnapshot: ScreenSnapshot = { windows: [], width: 0, height: 0 };
  private readonly lastNodes: Map<string, NodeData> = new Map<string, NodeData>();
  private readonly parentIds: Map<string, string> = new Map<string, string>();
  private readonly lastWindows: Map<string, WindowData> = new Map<string, WindowData>();
  private cachedScreen?: ScreenCache;
  private snapshotCounter: number = 0;

  register(handlers: Array<ToolHandler>): void {
    this.registerScreenTools(handlers);
    this.registerSystemTools(handlers);
    this.registerTouchTools(handlers);
    this.registerGestureTools(handlers);
    this.registerNodeTools(handlers);
    this.registerTextTools(handlers);
    this.registerUtilityTools(handlers);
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

  private async captureFresh(): Promise<ScreenSnapshot> {
    const snapshot = await accessibilityClient.capture();
    this.remember(snapshot);
    return snapshot;
  }

  private remember(snapshot: ScreenSnapshot): void {
    this.lastSnapshot = snapshot;
    this.lastNodes.clear();
    this.parentIds.clear();
    this.lastWindows.clear();
    for (let i = 0; i < snapshot.windows.length; i++) {
      const window = snapshot.windows[i];
      for (let j = 0; j < window.nodes.length; j++) {
        this.indexNode(window.nodes[j], window, '');
      }
    }
  }

  private indexNode(node: NodeData, window: WindowData, parentId: string): void {
    this.lastNodes.set(node.id, node);
    this.lastWindows.set(node.id, window);
    if (parentId.length > 0) {
      this.parentIds.set(node.id, parentId);
    }
    for (let i = 0; i < node.children.length; i++) {
      this.indexNode(node.children[i], window, node.id);
    }
  }

  private allNodesInOrder(snapshot: ScreenSnapshot): Array<NodeData> {
    const result: Array<NodeData> = [];
    for (let i = 0; i < snapshot.windows.length; i++) {
      const window = snapshot.windows[i];
      for (let j = 0; j < window.nodes.length; j++) {
        this.collectAll(window.nodes[j], result);
      }
    }
    return result;
  }

  private collectAll(node: NodeData, result: Array<NodeData>): void {
    result.push(node);
    for (let i = 0; i < node.children.length; i++) {
      this.collectAll(node.children[i], result);
    }
  }

  private collectFlat(node: NodeData, depth: number, includeOffscreen: boolean, result: Array<FlatNode>): void {
    const onscreen = isNodeOnscreen(node);
    if ((includeOffscreen || onscreen) && compactNode(node)) {
      result.push(new FlatNode(node, depth));
      for (let i = 0; i < node.children.length; i++) {
        this.collectFlat(node.children[i], depth + 1, includeOffscreen, result);
      }
    } else {
      for (let i = 0; i < node.children.length; i++) {
        this.collectFlat(node.children[i], depth, includeOffscreen, result);
      }
    }
  }

  private requireBy(reader: ArgReader, value: string): void {
    if (value !== 'text' && value !== 'content_desc' && value !== 'resource_id' && value !== 'class_name') {
      throw new Error('by: must be one of text, content_desc, resource_id, class_name');
    }
  }

  private async resolveSelectorAsync(reader: ArgReader, allowOffscreen: boolean, freshForNodeId: boolean = false): Promise<ResolvedNode> {
    const hasNodeId = reader.has('node_id');
    const hasBy = reader.has('by');
    const hasValue = reader.has('value');
    if (hasNodeId && (hasBy || hasValue)) {
      throw new Error('Specify either node_id or by/value, not both');
    }
    if (!hasNodeId && (!hasBy || !hasValue)) {
      throw new Error('Specify node_id or both by and value');
    }
    if (hasNodeId) {
      const nodeId = reader.requireString('node_id');
      if (freshForNodeId || this.lastNodes.size === 0) {
        await this.captureFresh();
      }
      const node = this.lastNodes.get(nodeId);
      if (node === undefined) {
        throw new Error(`Node not found: ${nodeId}`);
      }
      return { snapshot: this.lastSnapshot, node };
    }
    const by = reader.requireString('by');
    this.requireBy(reader, by);
    const value = reader.requireString('value');
    const exact = reader.optionalBool('exact_match', false);
    const snapshot = await this.captureFresh();
    return this.finishSelectorCapture(by, value, exact, allowOffscreen);
  }

  private finishSelectorCapture(by: string, value: string, exact: boolean, allowOffscreen: boolean): ResolvedNode {
    const snapshot = this.lastSnapshot;
    const matches: Array<NodeData> = [];
    const all = this.allNodesInOrder(snapshot);
    for (let i = 0; i < all.length; i++) {
      const candidate = all[i];
      if (!allowOffscreen && !isNodeOnscreen(candidate)) {
        continue;
      }
      if (nodeMatches(candidate, by, value, exact)) {
        matches.push(candidate);
      }
    }
    if (matches.length === 0) {
      throw new Error('Node not found');
    }
    if (matches.length > 1) {
      const limit = Math.min(matches.length, 5);
      const list: Array<NodeJson> = [];
      for (let i = 0; i < limit; i++) {
        const clone = toNodeJson(matches[i]);
        clone.text = clone.text === null ? null : truncate(clone.text, 100);
        clone.contentDescription = clone.contentDescription === null ? null : truncate(clone.contentDescription, 100);
        list.push(clone);
      }
      const scope = allowOffscreen ? '' : ' on-screen ';
      const wrapper: NodesJson = { nodes: list };
      throw new Error(`${UNTRUSTED_CONTENT_WARNING}\nAmbiguous selector: ${matches.length}${scope}nodes match by=${by} value=${value}\n${JSON.stringify(wrapper)}`);
    }
    return { snapshot, node: matches[0] };
  }

  private registerScreenTools(handlers: Array<ToolHandler>): void {
    const stateSchema = schemaObject();
    addProp(stateSchema, 'include_screenshot', bool('Adds a low-resolution screenshot.'), false);
    addProp(stateSchema, 'annotate', bool('Draws node boxes and ids on the screenshot.'), false);
    addProp(stateSchema, 'cursor', str('Cursor of a previous result, in the form <id>.<page>.'), false);
    addProp(stateSchema, 'include_offscreen', bool('Lists off-screen nodes.'), false);
    addProp(stateSchema, 'include_hierarchy', bool('Adds hierarchy sections.'), false);
    this.addTool(handlers, 'get_screen_state', 'Returns the current accessibility screen state as compact text.', stateSchema, async (args) => {
      return await this.getScreenState(args);
    });

    const nodeShotsSchema = schemaObject();
    addProp(nodeShotsSchema, 'node_ids', arr(str(), 'Node ids from get_screen_state.', 1, 100), true);
    addProp(nodeShotsSchema, 'allow_scroll', bool('Scrolls the app to capture nodes whole.'), false);
    this.addTool(handlers, 'get_node_screenshots', 'Returns cropped screenshots of accessibility nodes.', nodeShotsSchema, async (args) => {
      const reader = new ArgReader(args);
      const ids = reader.requireStringArray('node_ids');
      if (ids.length === 0 || ids.length > 100) {
        throw new Error('node_ids: must contain between 1 and 100 node ids');
      }
      const seen = new Set<string>();
      for (let i = 0; i < ids.length; i++) {
        if (seen.has(ids[i])) {
          throw new Error('node_ids: must not contain duplicates');
        }
        seen.add(ids[i]);
      }
      const allowScroll = reader.optionalBool('allow_scroll', false);
      await this.captureFresh();
      const lines: Array<string> = [];
      for (let i = 0; i < ids.length; i++) {
        lines.push('');
      }
      const images: Array<ToolContent> = [];
      let imageNumber = 0;
      let scrolled = false;
      const pendingCapture: Array<NodeData> = [];
      const pendingIndexes: Array<number> = [];
      for (let i = 0; i < ids.length; i++) {
        const node = this.lastNodes.get(ids[i]);
        if (node === undefined) {
          lines[i] = `${ids[i]}: not found`;
          continue;
        }
        if (isNodeOnscreen(node)) {
          pendingIndexes.push(i);
          pendingCapture.push(node);
          continue;
        }
        lines[i] = `${ids[i]}: not visible: off screen`;
      }
      if (pendingCapture.length > 0) {
        const snapshot = this.lastSnapshot;
        const captured = await screenshotService.captureNodeScreenshots(snapshot, pendingCapture);
        for (let i = 0; i < pendingCapture.length; i++) {
          const index = pendingIndexes[i];
          const result = captured[i];
          if (result.image !== undefined) {
            imageNumber += 1;
            lines[index] = `${ids[index]}: image ${imageNumber}`;
            images.push(makeImageContent(result.image.base64, result.image.mimeType));
          } else {
            lines[index] = `${ids[index]}: not captured: ${result.reason ?? 'it could not be shown on screen'}`;
          }
        }
      }
      if (allowScroll) {
        for (let i = 0; i < ids.length; i++) {
          if (lines[i].includes(': image ') || lines[i].includes(': not found')) {
            continue;
          }
          const original = this.lastNodes.get(ids[i]);
          if (original === undefined) continue;
          const target = await this.scrollNodeIntoView(ids[i], original);
          if (target === undefined) {
            lines[i] = `${ids[i]}: not visible: off screen`;
            continue;
          }
          scrolled = true;
          const captured = await screenshotService.captureNodeScreenshots(this.lastSnapshot, [target]);
          await delay(350);
          if (captured.length > 0 && captured[0].image !== undefined) {
            imageNumber += 1;
            let suffix = '';
            if (target.bounds.top < 0 || target.bounds.left < 0 ||
              target.bounds.bottom > this.lastSnapshot.height || target.bounds.right > this.lastSnapshot.width) {
              suffix = ' (partial)';
            }
            lines[i] = `${ids[i]}: image ${imageNumber}${suffix}`;
            images.push(makeImageContent(captured[0].image.base64, captured[0].image.mimeType));
          } else {
            lines[i] = `${ids[i]}: not captured: ${captured.length > 0 && captured[0].reason !== undefined ? captured[0].reason : 'it could not be shown on screen'}`;
          }
        }
      }
      let body = lines.join('\n');
      if (scrolled) {
        body = `note:the app was scrolled; node ids have changed, read the screen again before using node ids\n${body}`;
      }
      return untrustedTextAndImagesResult(body, images);
    });
  }

  private async scrollNodeIntoView(id: string, original: NodeData): Promise<NodeData | undefined> {
    for (let attempt = 0; attempt < 5; attempt++) {
      const snapshot = await this.captureFresh();
      const candidate = this.findNodeByIdentity(snapshot, original);
      if (candidate === undefined) {
        return undefined;
      }
      if (isNodeOnscreen(candidate)) {
        return candidate;
      }
      const container = this.findScrollableAncestor(candidate);
      if (container === undefined) {
        return undefined;
      }
      let direction = 'down';
      if (candidate.bounds.bottom <= container.bounds.top) {
        direction = 'up';
      } else if (candidate.bounds.top >= container.bounds.bottom) {
        direction = 'down';
      } else if (candidate.bounds.right <= container.bounds.left) {
        direction = 'left';
      } else if (candidate.bounds.left >= container.bounds.right) {
        direction = 'right';
      } else {
        direction = candidate.bounds.top < container.bounds.top ? 'up' : 'down';
      }
      try {
        await accessibilityClient.scrollNode(container.id, direction);
      } catch (error) {
        return undefined;
      }
      await delay(350);
    }
    const finalSnapshot = await this.captureFresh();
    const finalNode = this.findNodeByIdentity(finalSnapshot, original);
    if (finalNode !== undefined && isNodeOnscreen(finalNode)) {
      return finalNode;
    }
    return undefined;
  }

  private findNodeByIdentity(snapshot: ScreenSnapshot, original: NodeData): NodeData | undefined {
    const all = this.allNodesInOrder(snapshot);
    let fallback: NodeData | undefined = undefined;
    for (let i = 0; i < all.length; i++) {
      const n = all[i];
      if (n.text !== original.text || n.description !== original.description ||
        n.resourceName !== original.resourceName || n.componentType !== original.componentType) {
        continue;
      }
      if (n.id === original.id) {
        return n;
      }
      if (fallback === undefined) {
        fallback = n;
      }
    }
    return fallback;
  }

  private async getScreenState(args: Record<string, Object>): Promise<CallToolResult> {
    const reader = new ArgReader(args);
    const includeScreenshot = reader.optionalBool('include_screenshot', false);
    const annotate = reader.optionalBool('annotate', true);
    const cursorValue = reader.optionalStringOrUndefined('cursor');
    const includeOffscreenArg = reader.optionalBool('include_offscreen', true);
    const includeHierarchyArg = reader.optionalBool('include_hierarchy', true);
    let snapshot: ScreenSnapshot;
    let includeOffscreen = includeOffscreenArg;
    let includeHierarchy = includeHierarchyArg;
    let page = 0;
    let cacheId = '';
    if (cursorValue !== undefined && cursorValue.length > 0) {
      const dot = cursorValue.lastIndexOf('.');
      if (dot <= 0) {
        throw new Error('cursor: expected <id>.<page>');
      }
      const parsedPage = Number.parseInt(cursorValue.substring(dot + 1), 10);
      if (!Number.isFinite(parsedPage) || parsedPage < 0) {
        throw new Error('cursor: invalid page');
      }
      page = parsedPage;
      cacheId = cursorValue.substring(0, dot);
      if (this.cachedScreen === undefined || this.cachedScreen.id !== cacheId) {
        const gone = 'note:the snapshot for this cursor is no longer available; call android_get_screen_state without cursor for a fresh result';
        return untrustedTextResult(includeScreenshot ? `${gone}\n${SCREENSHOT_ONLY_PAGE1_NOTE}` : gone);
      }
      snapshot = this.cachedScreen.snapshot;
      includeOffscreen = this.cachedScreen.includeOffscreen;
      includeHierarchy = this.cachedScreen.includeHierarchy;
    } else {
      snapshot = await this.captureFresh();
      this.snapshotCounter += 1;
      cacheId = `s${this.snapshotCounter}`;
      this.cachedScreen = new ScreenCache(cacheId, snapshot, includeOffscreen, includeHierarchy);
    }
    const result = this.formatScreenState(snapshot, includeOffscreen, includeHierarchy, page, cacheId);
    if (includeScreenshot && (cursorValue === undefined || cursorValue.length === 0)) {
      const shot = await screenshotService.captureScreenStateScreenshot(snapshot, annotate);
      return untrustedTextAndImagesResult(result, [makeImageContent(shot.base64, shot.mimeType)]);
    }
    if (includeScreenshot) {
      return untrustedTextResult(`${result}\n${SCREENSHOT_ONLY_PAGE1_NOTE}`);
    }
    return untrustedTextResult(result);
  }

  private formatScreenState(snapshot: ScreenSnapshot, includeOffscreen: boolean, includeHierarchy: boolean, page: number, cacheId: string): string {
    const lines: Array<string> = [];
    lines.push('note:flags: on=onscreen off=offscreen clk=clickable lclk=longClickable foc=focusable scr=scrollable edt=editable ena=enabled pwd=password');
    if (includeOffscreen) {
      lines.push('note:offscreen items require scroll_to_node before interaction');
    } else {
      lines.push('note:offscreen nodes are not listed (include_offscreen=false); call without it, or scroll, to see them');
    }
    let density = 0;
    let orientation = snapshot.width > snapshot.height ? 'landscape' : 'portrait';
    try {
      const displayInfo = display.getDefaultDisplaySync();
      density = Math.round(displayInfo.densityPixels * 160);
      if (displayInfo.orientation === display.Orientation.LANDSCAPE ||
        displayInfo.orientation === display.Orientation.LANDSCAPE_INVERTED) {
        orientation = 'landscape';
      } else if (displayInfo.orientation === display.Orientation.PORTRAIT ||
        displayInfo.orientation === display.Orientation.PORTRAIT_INVERTED) {
        orientation = 'portrait';
      }
    } catch (error) {
      // Keep the fallback values when display information is unavailable.
    }
    lines.push(`screen:${snapshot.width}x${snapshot.height} density:${density} orientation:${orientation}`);
    const pageSize = 200;
    const start = page * pageSize;
    let globalIndex = 0;
    let listedCount = 0;
    let hasMore = false;
    for (let wi = 0; wi < snapshot.windows.length; wi++) {
      const window = snapshot.windows[wi];
      const flat: Array<FlatNode> = [];
      for (let ni = 0; ni < window.nodes.length; ni++) {
        this.collectFlat(window.nodes[ni], 0, includeOffscreen, flat);
      }
      if (flat.length === 0) {
        continue;
      }
      const windowLines: Array<string> = [];
      const actionLines: Array<string> = [];
      const hierarchyLines: Array<string> = [];
      const focusedText = window.focused ? 'true' : 'false';
      const header = `--- window:${window.id} type:${window.type} pkg:${window.packageName} title:${window.title} layer:${window.layer} focused:${focusedText} ---`;
      const visibleFlat: Array<FlatNode> = [];
      for (let fi = 0; fi < flat.length; fi++) {
        const item = flat[fi];
        const absoluteIndex = globalIndex;
        globalIndex += 1;
        if (absoluteIndex < start || listedCount >= pageSize) {
          if (absoluteIndex >= start && listedCount >= pageSize) {
            hasMore = true;
          }
          continue;
        }
        listedCount += 1;
        visibleFlat.push(item);
        const node = item.node;
        const flags: Array<string> = [];
        flags.push(isNodeOnscreen(node) ? 'on' : 'off');
        if (node.clickable) flags.push('clk');
        if (node.longClickable) flags.push('lclk');
        if (node.focusable) flags.push('foc');
        if (node.scrollable) flags.push('scr');
        if (node.editable) flags.push('edt');
        if (node.enabled) flags.push('ena');
        if (node.password) flags.push('pwd');
        const text = node.text.length > 0 ? truncate(node.text, 100) : '-';
        const desc = node.description.length > 0 ? truncate(node.description, 100) : '-';
        const res = node.resourceName.length > 0 ? node.resourceName : '-';
        const cls = node.componentType.length > 0 ? node.componentType : '-';
        const bounds = `${node.bounds.left},${node.bounds.top},${node.bounds.right - node.bounds.left},${node.bounds.bottom - node.bounds.top}`;
        windowLines.push(`${node.id}\t${cls}\t${text}\t${desc}\t${res}\t${bounds}\t${flags.join(',')}`);
        const labels = actionLabels(node);
        if (labels.length > 0) {
          actionLines.push(`* ${node.id}: ${labels.join('¦')}`);
        }
        if (includeHierarchy) {
          let indent = '';
          for (let d = 0; d < item.depth; d++) {
            indent += '  ';
          }
          hierarchyLines.push(`${indent}${node.id}`);
        }
      }
      if (windowLines.length > 0) {
        lines.push(header);
        lines.push('node_id\tclass\ttext\tdesc\tres_id\tbounds\tflags');
        for (const line of windowLines) lines.push(line);
        if (actionLines.length > 0) {
          lines.push('Nodes with actions:');
          for (const line of actionLines) lines.push(line);
        }
        if (includeHierarchy) {
          lines.push('hierarchy:');
          for (const line of hierarchyLines) lines.push(line);
        }
      }
    }
    if (hasMore) {
      lines.push(`--- More nodes available. Use cursor=${cacheId}.${page + 1} to continue. ---`);
    }
    return lines.join('\n');
  }

  private registerSystemTools(handlers: Array<ToolHandler>): void {
    this.addTool(handlers, 'press_back', 'Presses the back button.', schemaObject(), async () => {
      await accessibilityClient.globalAction('back');
      return textContent('Back button press executed successfully');
    });
    this.addTool(handlers, 'press_home', 'Goes to the home screen.', schemaObject(), async () => {
      await accessibilityClient.globalAction('home');
      return textContent('Home button press executed successfully');
    });
    this.addTool(handlers, 'press_recents', 'Opens the recent apps screen.', schemaObject(), async () => {
      await accessibilityClient.globalAction('recents');
      return textContent('Recents button press executed successfully');
    });
    this.addTool(handlers, 'open_notifications', 'Pulls down the notification shade.', schemaObject(), async () => {
      await accessibilityClient.globalAction('notifications');
      return textContent('Open notifications executed successfully');
    });
    this.addTool(handlers, 'open_quick_settings', 'Opens the quick settings panel.', schemaObject(), async () => {
      await accessibilityClient.globalAction('quick_settings');
      return textContent('Open quick settings executed successfully');
    });
    this.addTool(handlers, 'lock_screen', 'Locks the screen.', schemaObject(), async () => {
      throw new Error('Action failed: locking the screen is not supported on HarmonyOS');
    });
    this.addTool(handlers, 'wake_screen', 'Turns the screen on.', schemaObject(), async () => {
      const active = power.isActive();
      const locked = await screenLock.isScreenLocked();
      if (!active) {
        throw new Error('Action failed: turning the screen on is not supported on HarmonyOS');
      }
      if (locked) {
        return textContent('Screen is on. The lock screen is showing and needs the user\'s credentials');
      }
      return textContent('Screen is on and unlocked');
    });
    this.addTool(handlers, 'dismiss_keyboard', 'Closes the on-screen keyboard when one is open.', schemaObject(), async () => {
      const snapshot = await this.captureFresh();
      const all = this.allNodesInOrder(snapshot);
      let hasFocusedEditable = false;
      for (let i = 0; i < all.length; i++) {
        if (all[i].editable && all[i].focused) {
          hasFocusedEditable = true;
          break;
        }
      }
      if (!hasFocusedEditable) {
        return textContent('No keyboard was open');
      }
      await accessibilityClient.globalAction('back');
      return textContent('Keyboard dismissed');
    });
  }

  private validateCoordinate(value: number, name: string): number {
    if (value < 0) {
      throw new Error(`${name}: must be 0 or more`);
    }
    return value;
  }

  private validateDuration(value: number, name: string): number {
    if (value < 1 || value > 60000) {
      throw new Error(`${name}: must be between 1 and 60000`);
    }
    return value;
  }

  private registerTouchTools(handlers: Array<ToolHandler>): void {
    const tapSchema = schemaObject();
    addProp(tapSchema, 'x', num('Horizontal coordinate.'), true);
    addProp(tapSchema, 'y', num('Vertical coordinate.'), true);
    this.addTool(handlers, 'tap', 'Perform a single tap at coordinates.', tapSchema, async (args) => {
      const reader = new ArgReader(args);
      const x = this.validateCoordinate(reader.requireNumber('x'), 'x');
      const y = this.validateCoordinate(reader.requireNumber('y'), 'y');
      await accessibilityClient.tap(x, y);
      return textContent(`Tap executed at (${x}, ${y})`);
    });

    const longSchema = schemaObject();
    addProp(longSchema, 'x', num(), true);
    addProp(longSchema, 'y', num(), true);
    addProp(longSchema, 'duration', integer('Duration in milliseconds.', 1, 60000), false);
    this.addTool(handlers, 'long_press', 'Long-press at coordinates.', longSchema, async (args) => {
      const reader = new ArgReader(args);
      const x = this.validateCoordinate(reader.requireNumber('x'), 'x');
      const y = this.validateCoordinate(reader.requireNumber('y'), 'y');
      const duration = this.validateDuration(reader.optionalNumber('duration', 1000), 'duration');
      await accessibilityClient.swipe(x, y, x, y, duration);
      return textContent(`Long press executed at (${x}, ${y}) for ${duration}ms`);
    });

    const doubleSchema = schemaObject();
    addProp(doubleSchema, 'x', num(), true);
    addProp(doubleSchema, 'y', num(), true);
    this.addTool(handlers, 'double_tap', 'Double-tap at coordinates.', doubleSchema, async (args) => {
      const reader = new ArgReader(args);
      const x = this.validateCoordinate(reader.requireNumber('x'), 'x');
      const y = this.validateCoordinate(reader.requireNumber('y'), 'y');
      await accessibilityClient.tap(x, y);
      await delay(80);
      await accessibilityClient.tap(x, y);
      return textContent(`Double tap executed at (${x}, ${y})`);
    });

    const swipeSchema = schemaObject();
    addProp(swipeSchema, 'x1', num(), true);
    addProp(swipeSchema, 'y1', num(), true);
    addProp(swipeSchema, 'x2', num(), true);
    addProp(swipeSchema, 'y2', num(), true);
    addProp(swipeSchema, 'duration', integer('Duration in milliseconds.', 1, 60000), false);
    this.addTool(handlers, 'swipe', 'Swipe from one coordinate to another.', swipeSchema, async (args) => {
      const reader = new ArgReader(args);
      const x1 = this.validateCoordinate(reader.requireNumber('x1'), 'x1');
      const y1 = this.validateCoordinate(reader.requireNumber('y1'), 'y1');
      const x2 = this.validateCoordinate(reader.requireNumber('x2'), 'x2');
      const y2 = this.validateCoordinate(reader.requireNumber('y2'), 'y2');
      const duration = this.validateDuration(reader.optionalNumber('duration', 300), 'duration');
      await accessibilityClient.swipe(x1, y1, x2, y2, duration);
      return textContent(`Swipe executed from (${x1}, ${y1}) to (${x2}, ${y2}) over ${duration}ms`);
    });

    const scrollSchema = schemaObject();
    addProp(scrollSchema, 'direction', str('Direction.', ['up', 'down', 'left', 'right']), true);
    addProp(scrollSchema, 'amount', str('Amount of screen to scroll.', ['small', 'medium', 'large']), false);
    addProp(scrollSchema, 'variance', integer('Random variance percentage.', 0, 20), false);
    this.addTool(handlers, 'scroll', 'Scrolls the screen in a direction.', scrollSchema, async (args) => {
      const reader = new ArgReader(args);
      const direction = reader.requireString('direction');
      if (direction !== 'up' && direction !== 'down' && direction !== 'left' && direction !== 'right') {
        throw new Error('direction: must be up, down, left or right');
      }
      const amount = reader.optionalString('amount', 'medium');
      if (amount !== 'small' && amount !== 'medium' && amount !== 'large') {
        throw new Error('amount: must be small, medium or large');
      }
      const variance = reader.optionalInt('variance', 5);
      if (variance < 0 || variance > 20) {
        throw new Error('variance: must be between 0 and 20');
      }
      const snapshot = await this.captureFresh();
      const width = snapshot.width > 0 ? snapshot.width : 1080;
      const height = snapshot.height > 0 ? snapshot.height : 1920;
      const share = amount === 'small' ? 0.25 : amount === 'large' ? 0.75 : 0.5;
      const change = 1 + ((Math.random() * 2 - 1) * variance) / 100;
      const centerX = width / 2 + (Math.random() * 2 - 1) * width * 0.1 * variance / 100;
      const centerY = height / 2 + (Math.random() * 2 - 1) * height * 0.1 * variance / 100;
      let x1 = centerX;
      let y1 = centerY;
      let x2 = centerX;
      let y2 = centerY;
      if (direction === 'up') {
        y1 = height * 0.75;
        y2 = y1 - height * share * change;
      } else if (direction === 'down') {
        y1 = height * 0.25;
        y2 = y1 + height * share * change;
      } else if (direction === 'left') {
        x1 = width * 0.75;
        x2 = x1 - width * share * change;
      } else {
        x1 = width * 0.25;
        x2 = x1 + width * share * change;
      }
      x1 = Math.max(0, Math.min(width - 1, x1));
      x2 = Math.max(0, Math.min(width - 1, x2));
      y1 = Math.max(0, Math.min(height - 1, y1));
      y2 = Math.max(0, Math.min(height - 1, y2));
      await accessibilityClient.swipe(x1, y1, x2, y2, 300);
      return textContent(`Scroll ${direction} (${amount}) executed`);
    });
  }

  private registerGestureTools(handlers: Array<ToolHandler>): void {
    const pinchSchema = schemaObject();
    addProp(pinchSchema, 'center_x', num(), true);
    addProp(pinchSchema, 'center_y', num(), true);
    addProp(pinchSchema, 'scale', num('Scale factor greater than 0.'), true);
    addProp(pinchSchema, 'duration', integer('Duration in milliseconds.', 1, 60000), false);
    this.addTool(handlers, 'pinch', 'Performs a pinch gesture around a point.', pinchSchema, async (args) => {
      const reader = new ArgReader(args);
      const cx = this.validateCoordinate(reader.requireNumber('center_x'), 'center_x');
      const cy = this.validateCoordinate(reader.requireNumber('center_y'), 'center_y');
      const scale = reader.requireNumber('scale');
      if (scale <= 0) {
        throw new Error('scale: must be greater than 0');
      }
      const duration = this.validateDuration(reader.optionalNumber('duration', 300), 'duration');
      const offset = 100;
      const endOffset = offset * scale;
      const path1: GesturePathData = {
        points: [
          { x: cx - offset, y: cy, time: 0 },
          { x: cx - endOffset, y: cy, time: duration },
        ],
      };
      const path2: GesturePathData = {
        points: [
          { x: cx + offset, y: cy, time: 0 },
          { x: cx + endOffset, y: cy, time: duration },
        ],
      };
      await accessibilityClient.customGesture([path1, path2]);
      const kind = scale > 1 ? 'zoom in' : 'zoom out';
      return textContent(`Pinch (${kind}) executed at (${cx}, ${cy}) with scale ${scale} over ${duration}ms`);
    });

    const gestureSchema = schemaObject();
    const pointSchema = objectSchema();
    addProp(pointSchema, 'x', num(), true);
    addProp(pointSchema, 'y', num(), true);
    addProp(pointSchema, 'time', integer('Milliseconds since gesture start.', 0), true);
    addProp(gestureSchema, 'paths', arr(arr(pointSchema, 'Path points.', 2), 'Gesture paths.', 1), true);
    this.addTool(handlers, 'custom_gesture', 'Performs a gesture described by finger paths.', gestureSchema, async (args) => {
      const reader = new ArgReader(args);
      const rawPaths = reader.requireArray('paths');
      if (rawPaths.length === 0) {
        throw new Error('paths: must not be empty');
      }
      const paths: Array<GesturePathData> = [];
      let totalPoints = 0;
      for (let i = 0; i < rawPaths.length; i++) {
        const rawPath = rawPaths[i];
        if (!Array.isArray(rawPath)) {
          throw new Error(`paths[${i}]: expected an array of points`);
        }
        const pointList = rawPath as Array<Object>;
        if (pointList.length < 2) {
          throw new Error(`paths[${i}]: must contain at least two points`);
        }
        const points: Array<GesturePointData> = [];
        let previousTime = -1;
        for (let j = 0; j < pointList.length; j++) {
          const point = pointList[j] as Record<string, Object>;
          const x = point['x'];
          const y = point['y'];
          const time = point['time'];
          if (typeof x !== 'number' || x < 0) {
            throw new Error(`paths[${i}][${j}].x: must be a non-negative number`);
          }
          if (typeof y !== 'number' || y < 0) {
            throw new Error(`paths[${i}][${j}].y: must be a non-negative number`);
          }
          if (typeof time !== 'number' || time < 0) {
            throw new Error(`paths[${i}][${j}].time: must be a non-negative number`);
          }
          if (j > 0 && (time as number) <= previousTime) {
            throw new Error(`paths[${i}][${j}].time: must grow strictly`);
          }
          previousTime = time as number;
          points.push({ x: x as number, y: y as number, time: time as number });
          totalPoints += 1;
        }
        paths.push({ points });
      }
      await accessibilityClient.customGesture(paths);
      return textContent(`Custom gesture executed with ${paths.length} path(s), total ${totalPoints} point(s)`);
    });
  }

  private registerNodeTools(handlers: Array<ToolHandler>): void {
    const findSchema = schemaObject();
    addProp(findSchema, 'by', str('Selector field.', ['text', 'content_desc', 'resource_id', 'class_name']), true);
    addProp(findSchema, 'value', str('Value to look for.'), true);
    addProp(findSchema, 'exact_match', bool('Matches the whole value, case included.'), false);
    addProp(findSchema, 'visible_only', bool('Returns only on-screen matches.'), false);
    this.addTool(handlers, 'find_nodes', 'Find UI nodes by text, content description, resource ID, or class name.', findSchema, async (args) => {
      const reader = new ArgReader(args);
      const by = reader.requireString('by');
      this.requireBy(reader, by);
      const value = reader.requireString('value');
      const exact = reader.optionalBool('exact_match', false);
      const visibleOnly = reader.optionalBool('visible_only', false);
      const snapshot = await this.captureFresh();
      const all = this.allNodesInOrder(snapshot);
      const matches: Array<NodeJson> = [];
      for (let i = 0; i < all.length; i++) {
        const node = all[i];
        if (visibleOnly && !isNodeOnscreen(node)) {
          continue;
        }
        if (nodeMatches(node, by, value, exact)) {
          matches.push(toNodeJson(node));
        }
      }
      return untrustedTextResult(JSON.stringify({ nodes: matches }));
    });

    this.registerNodeActionTool(handlers, 'click_node', 'Click an accessibility node by node_id or selector.', schemaObject(), async (args, reader) => {
      const resolved = await this.resolveSelectorAsync(reader, false);
      if (!resolved.node.clickable) {
        throw new Error(`Action failed: node '${resolved.node.id}' is not clickable`);
      }
      await accessibilityClient.click(resolved.node.id);
      return textContent(`Click performed on node '${resolved.node.id}'`);
    });
    this.registerNodeActionTool(handlers, 'long_click_node', 'Long-click an accessibility node by node_id or selector.', schemaObject(), async (args, reader) => {
      const resolved = await this.resolveSelectorAsync(reader, false);
      if (!resolved.node.longClickable) {
        throw new Error(`Action failed: node '${resolved.node.id}' is not long-clickable`);
      }
      await accessibilityClient.longClick(resolved.node.id);
      return textContent(`Long-click performed on node '${resolved.node.id}'`);
    });

    const performSchema = schemaObject();
    addProp(performSchema, 'action', str('Action label exactly as listed.'), true);
    this.registerNodeActionTool(handlers, 'perform_node_action', 'Run a labelled accessibility action on a node.', performSchema, async (args, reader) => {
      const actionLabel = reader.requireString('action');
      const resolved = await this.resolveSelectorAsync(reader, false);
      const labels = actionLabels(resolved.node);
      let selected: string | undefined = undefined;
      for (let i = 0; i < resolved.node.actions.length; i++) {
        const entry = resolved.node.actions[i];
        const label = entry.label.length > 0 ? entry.label : entry.name;
        if (label === actionLabel) {
          selected = entry.name;
          break;
        }
      }
      if (selected === undefined) {
        if (labels.length === 0) {
          throw new Error(`${UNTRUSTED_CONTENT_WARNING}\nNode '${resolved.node.id}' has no labelled actions`);
        }
        throw new Error(`${UNTRUSTED_CONTENT_WARNING}\nNode '${resolved.node.id}' has no action with that label (case-sensitive). Its actions: ${labels.join('¦')}`);
      }
      await accessibilityClient.performAction(resolved.node.id, selected);
      return textContent(`Action '${actionLabel}' performed on node '${resolved.node.id}'`);
    });

    const tapNodeSchema = schemaObject();
    addProp(tapNodeSchema, 'inset_percentage', num('Share of node kept free on each edge.'), false);
    this.registerNodeActionTool(handlers, 'tap_node', 'Tap a node with a touch gesture at a random point inside its bounds.', tapNodeSchema, async (args, reader) => {
      const inset = reader.optionalNumber('inset_percentage', 5.0);
      if (inset < 0.0 || inset > 45.0) {
        throw new Error('inset_percentage: must be between 0.0 and 45.0');
      }
      const resolved = await this.resolveSelectorAsync(reader, false);
      const bounds = resolved.node.bounds;
      const width = bounds.right - bounds.left;
      const height = bounds.bottom - bounds.top;
      const insetX = width * inset / 100;
      const insetY = height * inset / 100;
      const minX = bounds.left + insetX;
      const maxX = bounds.right - insetX;
      const minY = bounds.top + insetY;
      const maxY = bounds.bottom - insetY;
      if (minX > maxX || minY > maxY) {
        throw new Error('Action failed: node bounds are too small for the inset');
      }
      const x = Math.floor(minX + Math.random() * (maxX - minX));
      const y = Math.floor(minY + Math.random() * (maxY - minY));
      await accessibilityClient.tap(x, y);
      return textContent(`Tap executed at (${x}, ${y}) within node '${resolved.node.id}'`);
    });

    const scrollToSchema = schemaObject();
    addProp(scrollToSchema, 'direction', str('Scroll direction.', ['up', 'down', 'left', 'right']), true);
    this.registerNodeActionTool(handlers, 'scroll_to_node', 'Scrolls the nearest scrollable container until a node is visible.', scrollToSchema, async (args, reader) => {
      const direction = reader.requireString('direction');
      if (direction !== 'up' && direction !== 'down' && direction !== 'left' && direction !== 'right') {
        throw new Error('direction: must be up, down, left or right');
      }
      const hasSelector = !reader.has('node_id');
      if (hasSelector) {
        const resolved = await this.resolveSelectorAsync(reader, true);
        if (isNodeOnscreen(resolved.node)) {
          return textContent(`Node '${resolved.node.id}' is already visible`);
        }
        const startNode = resolved.node;
        for (let attempt = 1; attempt <= 5; attempt++) {
          const before = await this.captureFresh();
          const matches: Array<NodeData> = [];
          const all = this.allNodesInOrder(before);
          const by = reader.requireString('by');
          const value = reader.requireString('value');
          const exact = reader.optionalBool('exact_match', false);
          for (let i = 0; i < all.length; i++) {
            if (nodeMatches(all[i], by, value, exact)) {
              matches.push(all[i]);
            }
          }
          if (matches.length > 1) {
            throw new Error(`${UNTRUSTED_CONTENT_WARNING}\nAmbiguous selector: ${matches.length} nodes match by=${by} value=${value}`);
          }
          if (matches.length === 0) {
            throw new Error('Node not found');
          }
          const target = matches[0];
          if (isNodeOnscreen(target)) {
            return textContent(`Scrolled to node '${target.id}' (${attempt - 1} scroll(s))`);
          }
          const container = this.findScrollableAncestor(target);
          if (container === undefined) {
            throw new Error('Action failed: there is no scrollable container');
          }
          await accessibilityClient.scrollNode(container.id, direction);
          await delay(300);
        }
        await this.captureFresh();
        const finalMatches: Array<NodeData> = [];
        const allFinal = this.allNodesInOrder(this.lastSnapshot);
        const byFinal = reader.requireString('by');
        const valueFinal = reader.requireString('value');
        const exactFinal = reader.optionalBool('exact_match', false);
        for (let i = 0; i < allFinal.length; i++) {
          if (nodeMatches(allFinal[i], byFinal, valueFinal, exactFinal)) {
            finalMatches.push(allFinal[i]);
          }
        }
        if (finalMatches.length === 1 && isNodeOnscreen(finalMatches[0])) {
          return textContent(`Scrolled to node '${finalMatches[0].id}' (5 scroll(s))`);
        }
        throw new Error(`Action failed: node '${startNode.id}' is not visible after 5 scrolls`);
      }
      const nodeId = reader.requireString('node_id');
      let resolved = await this.resolveSelectorAsync(reader, true);
      if (isNodeOnscreen(resolved.node)) {
        return textContent(`Node '${nodeId}' is already visible`);
      }
      const original = resolved.node;
      let scrolls = 0;
      for (let attempt = 1; attempt <= 5; attempt++) {
        const container = this.findScrollableAncestor(resolved.node);
        if (container === undefined) {
          throw new Error('Action failed: there is no scrollable container');
        }
        await accessibilityClient.scrollNode(container.id, direction);
        await delay(300);
        scrolls += 1;
        const snapshot = await this.captureFresh();
        const all = this.allNodesInOrder(snapshot);
        const candidates: Array<NodeData> = [];
        for (let i = 0; i < all.length; i++) {
          const n = all[i];
          if (n.text === original.text && n.description === original.description && n.resourceName === original.resourceName && n.componentType === original.componentType) {
            candidates.push(n);
          }
        }
        if (candidates.length === 1) {
          resolved = { snapshot, node: candidates[0] };
          if (isNodeOnscreen(candidates[0])) {
            return textContent(`Scrolled to node '${candidates[0].id}' (${scrolls} scroll(s))`);
          }
        }
      }
      throw new Error('Action failed: node is not visible after 5 scrolls');
    });

    const scrollNodeSchema = schemaObject();
    addProp(scrollNodeSchema, 'direction', str('Scroll direction.', ['up', 'down', 'left', 'right']), true);
    this.registerNodeActionTool(handlers, 'scroll_node', 'Scrolls a scrollable node once.', scrollNodeSchema, async (args, reader) => {
      const direction = reader.requireString('direction');
      if (direction !== 'up' && direction !== 'down' && direction !== 'left' && direction !== 'right') {
        throw new Error('direction: must be up, down, left or right');
      }
      const resolved = await this.resolveSelectorAsync(reader, false);
      if (!resolved.node.scrollable) {
        throw new Error(`Action failed: node '${resolved.node.id}' is not scrollable`);
      }
      await accessibilityClient.scrollNode(resolved.node.id, direction);
      return textContent(`Scrolled node '${resolved.node.id}' ${direction}`);
    });
  }

  private registerNodeActionTool(handlers: Array<ToolHandler>, name: string, description: string, extraSchema: JsonSchema, handler: (args: Record<string, Object>, reader: ArgReader) => Promise<CallToolResult>): void {
    const schema = schemaObject();
    addProp(schema, 'node_id', str('Node id from get_screen_state or find_nodes.'), false);
    addProp(schema, 'by', str('Selector field.', ['text', 'content_desc', 'resource_id', 'class_name']), false);
    addProp(schema, 'value', str('Selector value.'), false);
    addProp(schema, 'exact_match', bool('Matches the whole value, case included.'), false);
    if (extraSchema.properties !== undefined) {
      const names = Object.keys(extraSchema.properties);
      for (let i = 0; i < names.length; i++) {
        const key = names[i];
        const required = extraSchema.required !== undefined && extraSchema.required.includes(key);
        addProp(schema, key, extraSchema.properties[key], required);
      }
    }
    this.addTool(handlers, name, description, schema, async (args) => {
      return await handler(args, new ArgReader(args));
    });
  }

  private findScrollableAncestor(node: NodeData): NodeData | undefined {
    let currentId = node.id;
    let guard = 0;
    while (guard < 64) {
      guard += 1;
      const parentId = this.parentIds.get(currentId);
      if (parentId === undefined) {
        return undefined;
      }
      const parent = this.lastNodes.get(parentId);
      if (parent === undefined) {
        return undefined;
      }
      if (parent.scrollable) {
        return parent;
      }
      currentId = parentId;
    }
    return undefined;
  }

  private registerTextTools(handlers: Array<ToolHandler>): void {
    const appendSchema = this.textSchema(false, false, false);
    this.registerNodeActionTool(handlers, 'type_append_text', 'Types text at the end of a field.', appendSchema, async (args, reader) => {
      const text = reader.requireString('text', true);
      if (text.length < 1 || text.length > 2000) {
        throw new Error('text: must be between 1 and 2000 characters');
      }
      this.validateTypingOptions(reader);
      const resolved = await this.resolveSelectorAsync(reader, false);
      const updated = await this.typeIntoNode(resolved.node, resolved.node.text + text);
      return untrustedTextResult(`Typed ${text.length} characters at end of node '${resolved.node.id}'.\nField content: ${updated}`);
    });

    const insertSchema = this.textSchema(true, false, false);
    this.registerNodeActionTool(handlers, 'type_insert_text', 'Types text at a position of a field.', insertSchema, async (args, reader) => {
      const text = reader.requireString('text', true);
      if (text.length < 1 || text.length > 2000) {
        throw new Error('text: must be between 1 and 2000 characters');
      }
      const offset = reader.requireInt('offset');
      this.validateTypingOptions(reader);
      const resolved = await this.resolveSelectorAsync(reader, false);
      if (offset < 0 || offset > resolved.node.text.length) {
        throw new Error('offset: must be between 0 and the length of the current text');
      }
      const value = resolved.node.text.substring(0, offset) + text + resolved.node.text.substring(offset);
      const updated = await this.typeIntoNode(resolved.node, value);
      return untrustedTextResult(`Typed ${text.length} characters at offset ${offset} in node '${resolved.node.id}'.\nField content: ${updated}`);
    });

    const replaceSchema = schemaObject();
    addProp(replaceSchema, 'search', str('Text to find.'), true);
    addProp(replaceSchema, 'new_text', str('Replacement text.'), true);
    this.registerNodeActionTool(handlers, 'type_replace_text', 'Replaces text in a field with new text.', replaceSchema, async (args, reader) => {
      const search = reader.requireString('search', true);
      const newText = reader.requireString('new_text', true);
      if (search.length === 0 || search.length > 10000) {
        throw new Error('search: must be between 1 and 10000 characters');
      }
      if (newText.length > 2000) {
        throw new Error('new_text: must be at most 2000 characters');
      }
      this.validateTypingOptions(reader);
      const resolved = await this.resolveSelectorAsync(reader, false);
      const index = resolved.node.text.indexOf(search);
      if (index < 0) {
        throw new Error('Node not found: search text is not in the field');
      }
      const value = resolved.node.text.substring(0, index) + newText + resolved.node.text.substring(index + search.length);
      const updated = await this.typeIntoNode(resolved.node, value);
      return untrustedTextResult(`Replaced ${search.length} characters with ${newText.length} characters in node '${resolved.node.id}'.\nField content: ${updated}`);
    });

    const clearSchema = schemaObject();
    this.registerNodeActionTool(handlers, 'type_clear_text', 'Clears a field.', clearSchema, async (args, reader) => {
      this.validateTypingOptions(reader);
      const resolved = await this.resolveSelectorAsync(reader, false);
      const updated = await this.typeIntoNode(resolved.node, '');
      return untrustedTextResult(`Text cleared from node '${resolved.node.id}'.\nField content: ${updated}`);
    });

    const keySchema = schemaObject();
    addProp(keySchema, 'key', str('Key to press.', ['ENTER', 'BACK', 'DEL', 'HOME', 'TAB', 'SPACE']), true);
    this.addTool(handlers, 'press_key', 'Presses a key.', keySchema, async (args) => {
      const reader = new ArgReader(args);
      const key = reader.requireString('key');
      if (key === 'BACK') {
        await accessibilityClient.globalAction('back');
        return textContent(`Key '${key}' pressed successfully`);
      }
      if (key === 'HOME') {
        await accessibilityClient.globalAction('home');
        return textContent(`Key '${key}' pressed successfully`);
      }
      if (key !== 'ENTER' && key !== 'DEL' && key !== 'TAB' && key !== 'SPACE') {
        throw new Error('key: must be one of ENTER, BACK, DEL, HOME, TAB, SPACE');
      }
      const snapshot = await this.captureFresh();
      const all = this.allNodesInOrder(snapshot);
      let focused: NodeData | undefined = undefined;
      for (let i = 0; i < all.length; i++) {
        if (all[i].editable && all[i].focused) {
          focused = all[i];
          break;
        }
      }
      if (focused === undefined) {
        throw new Error('Node not found: no editable field has focus');
      }
      let value = focused.text;
      if (key === 'ENTER') {
        value += '\n';
      } else if (key === 'TAB') {
        value += '\t';
      } else if (key === 'SPACE') {
        value += ' ';
      } else if (key === 'DEL' && value.length > 0) {
        value = value.substring(0, value.length - 1);
      }
      if (key === 'DEL' && focused.text.length === 0) {
        return textContent(`Key '${key}' pressed successfully`);
      }
      await this.typeIntoNode(focused, value);
      return textContent(`Key '${key}' pressed successfully`);
    });
  }

  private textSchema(requireOffset: boolean, _replace: boolean, _clear: boolean): JsonSchema {
    const schema = schemaObject();
    addProp(schema, 'text', str('Text to type.'), true);
    if (requireOffset) {
      addProp(schema, 'offset', integer('Insertion offset.'), true);
    }
    addProp(schema, 'typing_speed', integer('Typing delay between characters.', 10, 5000), false);
    addProp(schema, 'typing_speed_variance', integer('Random typing delay variance.', 0), false);
    return schema;
  }

  private validateTypingOptions(reader: ArgReader): void {
    const speed = reader.optionalInt('typing_speed', 250);
    if (speed < 10 || speed > 5000) {
      throw new Error('typing_speed: must be between 10 and 5000');
    }
    const variance = reader.optionalInt('typing_speed_variance', 50);
    if (variance < 0 || variance > speed) {
      throw new Error('typing_speed_variance: must be between 0 and typing_speed');
    }
  }

  private async typeIntoNode(node: NodeData, newText: string): Promise<string> {
    if (!node.editable) {
      throw new Error(`Action failed: node '${node.id}' is not editable`);
    }
    await accessibilityClient.click(node.id);
    await delay(100);
    return await accessibilityClient.setText(node.id, newText);
  }

  private registerUtilityTools(handlers: Array<ToolHandler>): void {
    this.addTool(handlers, 'get_clipboard', 'Returns the text of the clipboard as JSON.', schemaObject(), async () => {
      await accessibilityClient.capture();
      try {
        const systemPasteboard = pasteboard.getSystemPasteboard();
        const data = systemPasteboard.getDataSync();
        const text = data.getPrimaryText();
        return untrustedTextResult(JSON.stringify({ text: text.length > 0 ? text : null }));
      } catch (error) {
        throw new Error(`Action failed: Clipboard could not be read (${messageOf(error as Object)})`);
      }
    });
    const setClipboardSchema = schemaObject();
    addProp(setClipboardSchema, 'text', str('Text to place on the clipboard.'), true);
    this.addTool(handlers, 'set_clipboard', 'Puts text on the clipboard.', setClipboardSchema, async (args) => {
      const reader = new ArgReader(args);
      const text = reader.requireString('text', true);
      try {
        const data = pasteboard.createPlainTextData(text);
        pasteboard.getSystemPasteboard().setDataSync(data);
      } catch (error) {
        throw new Error(`Action failed: Clipboard could not be set (${messageOf(error as Object)})`);
      }
      return textContent(`Clipboard set successfully (${text.length} characters)`);
    });

    const waitNodeSchema = schemaObject();
    addProp(waitNodeSchema, 'by', str('Selector field.', ['text', 'content_desc', 'resource_id', 'class_name']), true);
    addProp(waitNodeSchema, 'value', str('Value to look for.'), true);
    addProp(waitNodeSchema, 'timeout', integer('Maximum wait in milliseconds.', 1, 30000), true);
    this.addTool(handlers, 'wait_for_node', 'Waits until a matching node appears.', waitNodeSchema, async (args) => {
      const reader = new ArgReader(args);
      const by = reader.requireString('by');
      this.requireBy(reader, by);
      const value = reader.requireString('value');
      const timeout = reader.requireInt('timeout');
      if (timeout < 1 || timeout > 30000) {
        throw new Error('timeout: must be between 1 and 30000');
      }
      const started = Date.now();
      let attempts = 0;
      while (true) {
        attempts += 1;
        const snapshot = await this.captureFresh();
        const all = this.allNodesInOrder(snapshot);
        for (let i = 0; i < all.length; i++) {
          if (nodeMatches(all[i], by, value, false)) {
            const elapsed = Date.now() - started;
            return untrustedTextResult(JSON.stringify({
              found: true,
              elapsedMs: elapsed,
              attempts,
              node: toNodeJson(all[i]),
            }));
          }
        }
        const elapsed = Date.now() - started;
        if (elapsed >= timeout) {
          return untrustedTextResult(JSON.stringify({ found: false, elapsedMs: elapsed, attempts }));
        }
        await delay(Math.min(500, Math.max(1, timeout - elapsed)));
      }
    });

    const waitIdleSchema = schemaObject();
    addProp(waitIdleSchema, 'timeout', integer('Maximum wait in milliseconds.', 1, 30000), true);
    addProp(waitIdleSchema, 'match_percentage', integer('Required similarity percentage.', 0, 100), false);
    this.addTool(handlers, 'wait_for_idle', 'Waits until the screen stops changing.', waitIdleSchema, async (args) => {
      const reader = new ArgReader(args);
      const timeout = reader.requireInt('timeout');
      if (timeout < 1 || timeout > 30000) {
        throw new Error('timeout: must be between 1 and 30000');
      }
      const matchPercentage = reader.optionalInt('match_percentage', 100);
      if (matchPercentage < 0 || matchPercentage > 100) {
        throw new Error('match_percentage: must be between 0 and 100');
      }
      const started = Date.now();
      let previous: Array<number> | undefined = undefined;
      let lastSimilarity = 0;
      while (true) {
        const snapshot = await this.captureFresh();
        const fingerprint = this.screenFingerprint(snapshot);
        if (previous !== undefined) {
          lastSimilarity = this.fingerprintSimilarity(previous, fingerprint);
          if (lastSimilarity >= matchPercentage) {
            return untrustedTextResult(JSON.stringify({
              message: 'UI is idle',
              elapsedMs: Date.now() - started,
              similarity: lastSimilarity,
            }));
          }
        }
        previous = fingerprint;
        const elapsed = Date.now() - started;
        if (elapsed >= timeout) {
          return untrustedTextResult(JSON.stringify({
            message: `Operation timed out after ${timeout}ms waiting for UI idle. Retry if the operation is long-running.`,
            elapsedMs: elapsed,
            similarity: lastSimilarity,
          }));
        }
        await delay(Math.min(500, Math.max(1, timeout - elapsed)));
      }
    });

    const detailsSchema = schemaObject();
    addProp(detailsSchema, 'node_ids', arr(str(), 'Node ids from get_screen_state.', 1), true);
    this.addTool(handlers, 'get_node_details', 'Returns full details for previously observed node IDs.', detailsSchema, async (args) => {
      const reader = new ArgReader(args);
      const ids = reader.requireStringArray('node_ids');
      if (ids.length === 0) {
        throw new Error('node_ids: must contain at least one node id');
      }
      if (this.lastNodes.size === 0) {
        await this.captureFresh();
      }
      const lines: Array<string> = ['node_id\ttext\tdesc\tpassword\tactions'];
      for (let i = 0; i < ids.length; i++) {
        const node = this.lastNodes.get(ids[i]);
        if (node === undefined) {
          lines.push(`${ids[i]}\tnot_found\tnot_found\tnot_found\tnot_found`);
          continue;
        }
        const text = node.text.length > 0 ? node.text : '-';
        const desc = node.description.length > 0 ? node.description : '-';
        const labels = actionLabels(node);
        const actions = labels.length > 0 ? labels.join('¦') : '-';
        lines.push(`${ids[i]}\t${text}\t${desc}\t${node.password ? 'true' : 'false'}\t${actions}`);
      }
      return untrustedTextResult(lines.join('\n'));
    });
  }

  private screenFingerprint(snapshot: ScreenSnapshot): Array<number> {
    const fingerprint: Array<number> = [];
    for (let i = 0; i < 256; i++) {
      fingerprint.push(0);
    }
    const all = this.allNodesInOrder(snapshot);
    for (let i = 0; i < all.length; i++) {
      const node = all[i];
      const value = `${node.componentType}|${node.text}|${node.description}|${node.resourceName}|${node.bounds.left},${node.bounds.top},${node.bounds.right},${node.bounds.bottom}`;
      let hash = 0;
      for (let j = 0; j < value.length; j++) {
        hash = (hash * 31 + value.charCodeAt(j)) % 9973;
      }
      const index = i % 256;
      fingerprint[index] = fingerprint[index] * 31 + hash;
      fingerprint[index] = fingerprint[index] % 1000003;
    }
    return fingerprint;
  }

  private fingerprintSimilarity(a: Array<number>, b: Array<number>): number {
    let matches = 0;
    for (let i = 0; i < 256; i++) {
      if (a[i] === b[i]) {
        matches += 1;
      }
    }
    return Math.round((matches * 100) / 256);
  }
}
