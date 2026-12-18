export interface BoundsData {
  left: number;
  top: number;
  right: number;
  bottom: number;
}

export interface ActionData {
  name: string;
  label: string;
}

export interface NodeData {
  id: string;
  text: string;
  description: string;
  resourceName: string;
  componentType: string;
  packageName: string;
  bounds: BoundsData;
  clickable: boolean;
  longClickable: boolean;
  focusable: boolean;
  scrollable: boolean;
  editable: boolean;
  enabled: boolean;
  visible: boolean;
  password: boolean;
  focused: boolean;
  actions: Array<ActionData>;
  children: Array<NodeData>;
}

export interface WindowData {
  id: number;
  type: string;
  packageName: string;
  title: string;
  layer: number;
  focused: boolean;
  nodes: Array<NodeData>;
}

export interface ScreenSnapshot {
  windows: Array<WindowData>;
  width: number;
  height: number;
}

export interface GesturePointData {
  x: number;
  y: number;
  time: number;
}

export interface GesturePathData {
  points: Array<GesturePointData>;
}

export interface RpcRequest {
  id: number;
  method: string;
  args: Record<string, Object>;
}

export interface RpcResponse {
  id: number;
  ok: boolean;
  result?: Object;
  error?: string;
}

export const ACCESSIBILITY_RPC_PORT = 18081;
export const ACCESSIBILITY_NOT_ENABLED =
  'Accessibility service not enabled. Please enable it in Settings > Accessibility.';
