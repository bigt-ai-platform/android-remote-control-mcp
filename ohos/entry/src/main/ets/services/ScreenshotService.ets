import { screenshot } from '@kit.ArkUI';
import { image } from '@kit.ImageKit';
import { common2D, drawing } from '@kit.ArkGraphics2D';
import { util } from '@kit.ArkTS';
import { BoundsData, NodeData, ScreenSnapshot } from './accessibility/AccessibilityModels';

export interface ScreenshotData {
  base64: string;
  width: number;
  height: number;
  mimeType: string;
}

export interface NodeScreenshotRequest {
  id: string;
  bounds: BoundsData;
}

export interface NodeScreenshotResult {
  image?: ScreenshotData;
  reason?: string;
}

const MAX_IMAGE_SIZE = 700;
const DEFAULT_QUALITY = 80;

interface BufferImage {
  pixels: ArrayBuffer;
  width: number;
  height: number;
  pixelFormat: image.PixelMapFormat;
  alphaType: image.AlphaType;
  stride: number;
  bytesPerPixel: number;
}

function clamp(value: number, min: number, max: number): number {
  if (value < min) return min;
  if (value > max) return max;
  return value;
}

function isNodeOnscreen(node: NodeData): boolean {
  if (!node.visible) return false;
  return node.bounds.right > node.bounds.left &&
    node.bounds.bottom > node.bounds.top &&
    node.bounds.right > 0 &&
    node.bounds.bottom > 0;
}

function collectNodes(node: NodeData, out: Array<NodeData>): void {
  out.push(node);
  for (let i = 0; i < node.children.length; i++) {
    collectNodes(node.children[i], out);
  }
}

function bytesPerPixelOf(format: image.PixelMapFormat): number {
  if (format === image.PixelMapFormat.RGB_565) return 2;
  if (format === image.PixelMapFormat.RGBA_1010102 || format === image.PixelMapFormat.YCBCR_P010 ||
    format === image.PixelMapFormat.YCRCB_P010) return 4;
  return 4;
}

export class ScreenshotService {
  async captureScreen(): Promise<image.PixelMap> {
    try {
      return await screenshot.capture();
    } catch (error) {
      const message = this.errorMessage(error);
      if (message.toLowerCase().includes('permission') || message.includes('201') ||
        message.includes('2303501') || message.includes('2303502')) {
        throw new Error('Permission denied: screen capture is not available');
      }
      throw new Error(`Action failed: screenshot capture failed (${message})`);
    }
  }

  async captureScreenStateScreenshot(
    snapshot: ScreenSnapshot,
    annotate: boolean,
  ): Promise<ScreenshotData> {
    const source = await this.captureScreen();
    let work: image.PixelMap | undefined = undefined;
    try {
      const bufferImage = await this.readBuffer(source);
      work = await this.createEditablePixelMap(bufferImage);
      await this.resizeToFit(work, MAX_IMAGE_SIZE);
      if (annotate) {
        this.annotate(work, snapshot);
      }
      return await this.encode(work, DEFAULT_QUALITY);
    } finally {
      if (work !== undefined) {
        await work.release().catch(() => {});
      }
      await source.release().catch(() => {});
    }
  }

  async captureNodeScreenshots(
    snapshot: ScreenSnapshot,
    nodes: Array<NodeData>,
  ): Promise<Array<NodeScreenshotResult>> {
    const results: Array<NodeScreenshotResult> = [];
    if (nodes.length === 0) {
      return results;
    }
    const source = await this.captureScreen();
    try {
      const bufferImage = await this.readBuffer(source);
      for (let i = 0; i < nodes.length; i++) {
        const node = nodes[i];
        if (!isNodeOnscreen(node)) {
          results.push({ reason: 'not on screen' });
          continue;
        }
        const scaleX = bufferImage.width / Math.max(1, snapshot.width);
        const scaleY = bufferImage.height / Math.max(1, snapshot.height);
        const left = Math.max(0, Math.floor(node.bounds.left * scaleX));
        const top = Math.max(0, Math.floor(node.bounds.top * scaleY));
        const right = Math.min(bufferImage.width, Math.ceil(node.bounds.right * scaleX));
        const bottom = Math.min(bufferImage.height, Math.ceil(node.bounds.bottom * scaleY));
        if (right <= left || bottom <= top) {
          results.push({ reason: 'bounds are empty on screen' });
          continue;
        }
        const crop = this.sliceBuffer(bufferImage, left, top, right - left, bottom - top);
        const pixelMap = await this.createEditablePixelMap(crop);
        try {
          await this.resizeToFit(pixelMap, MAX_IMAGE_SIZE);
          results.push({ image: await this.encode(pixelMap, DEFAULT_QUALITY) });
        } finally {
          await pixelMap.release().catch(() => {});
        }
      }
    } finally {
      await source.release().catch(() => {});
    }
    return results;
  }

  private async readBuffer(source: image.PixelMap): Promise<BufferImage> {
    const info = source.getImageInfoSync();
    const width = info.size.width;
    const height = info.size.height;
    const rawBytes = source.getPixelBytesNumber();
    const bytes = new ArrayBuffer(rawBytes);
    await source.readPixelsToBuffer(bytes);
    const stride = source.getBytesNumberPerRow();
    const bytesPerPixel = Math.max(1, Math.round(stride / Math.max(1, width)));
    let packed = bytes;
    if (stride !== width * bytesPerPixel) {
      packed = new ArrayBuffer(width * height * bytesPerPixel);
      const src = new Uint8Array(bytes);
      const dst = new Uint8Array(packed);
      const rowBytes = Math.min(stride, width * bytesPerPixel);
      for (let y = 0; y < height; y++) {
        dst.set(src.subarray(y * stride, y * stride + rowBytes), y * rowBytes);
      }
    }
    return {
      pixels: packed,
      width,
      height,
      pixelFormat: info.pixelFormat,
      alphaType: info.alphaType,
      stride,
      bytesPerPixel,
    };
  }

  private async createEditablePixelMap(buffer: BufferImage): Promise<image.PixelMap> {
    const options: image.InitializationOptions = {
      size: { width: buffer.width, height: buffer.height },
      srcPixelFormat: buffer.pixelFormat,
      pixelFormat: buffer.pixelFormat,
      editable: true,
      alphaType: buffer.alphaType,
    };
    return await image.createPixelMapFromPixels(buffer.pixels.slice(0), options);
  }

  private sliceBuffer(buffer: BufferImage, x: number, y: number, width: number, height: number): BufferImage {
    const bpp = buffer.bytesPerPixel;
    const out = new ArrayBuffer(width * height * bpp);
    const src = new Uint8Array(buffer.pixels);
    const dst = new Uint8Array(out);
    for (let row = 0; row < height; row++) {
      const srcStart = (y + row) * buffer.width * bpp + x * bpp;
      dst.set(src.subarray(srcStart, srcStart + width * bpp), row * width * bpp);
    }
    return {
      pixels: out,
      width,
      height,
      pixelFormat: buffer.pixelFormat,
      alphaType: buffer.alphaType,
      stride: width * bpp,
      bytesPerPixel: bpp,
    };
  }

  private async resizeToFit(pixelMap: image.PixelMap, maxSize: number): Promise<void> {
    const info = pixelMap.getImageInfoSync();
    const width = info.size.width;
    const height = info.size.height;
    const longest = Math.max(width, height);
    if (longest <= maxSize || longest <= 0) {
      return;
    }
    const scale = maxSize / longest;
    await pixelMap.scale(scale, scale);
  }

  private annotate(pixelMap: image.PixelMap, snapshot: ScreenSnapshot): void {
    const info = pixelMap.getImageInfoSync();
    const bitmapWidth = info.size.width;
    const bitmapHeight = info.size.height;
    const screenWidth = Math.max(1, snapshot.width);
    const screenHeight = Math.max(1, snapshot.height);
    const canvas = new drawing.Canvas(pixelMap);
    const density = bitmapWidth / 360;
    const pen = new drawing.Pen();
    pen.setColor(255, 255, 0, 0);
    pen.setStrokeWidth(Math.max(1, 2 * density));
    pen.setAntiAlias(true);
    try {
      pen.setPathEffect(drawing.PathEffect.createDashPathEffect([6 * density, 3 * density], 0));
    } catch (error) {
      // Dashed lines are optional; keep the solid outline when the path effect is unavailable.
    }
    const labelBg = new drawing.Brush();
    labelBg.setColor(180, 255, 0, 0);
    labelBg.setAntiAlias(true);
    const labelText = new drawing.Brush();
    labelText.setColor(255, 255, 255, 255);
    labelText.setAntiAlias(true);
    const font = new drawing.Font();
    const textSize = Math.max(8, 10 * density);
    font.setSize(textSize);
    const padding = Math.max(2, 2 * density);
    const all: Array<NodeData> = [];
    for (let wi = 0; wi < snapshot.windows.length; wi++) {
      const window = snapshot.windows[wi];
      for (let ni = 0; ni < window.nodes.length; ni++) {
        collectNodes(window.nodes[ni], all);
      }
    }
    for (let i = 0; i < all.length; i++) {
      const node = all[i];
      if (!isNodeOnscreen(node)) continue;
      const left = clamp((node.bounds.left * bitmapWidth) / screenWidth, 0, bitmapWidth);
      const top = clamp((node.bounds.top * bitmapHeight) / screenHeight, 0, bitmapHeight);
      const right = clamp((node.bounds.right * bitmapWidth) / screenWidth, 0, bitmapWidth);
      const bottom = clamp((node.bounds.bottom * bitmapHeight) / screenHeight, 0, bitmapHeight);
      if (right <= left || bottom <= top) continue;
      const rect: common2D.Rect = { left, top, right, bottom };
      canvas.attachPen(pen);
      canvas.drawRect(rect);
      canvas.detachPen();
      const label = node.id.startsWith('node_') ? node.id.substring(5) : node.id;
      let textWidth = label.length * textSize * 0.6;
      try {
        textWidth = font.measureText(label, drawing.TextEncoding.TEXT_ENCODING_UTF8);
      } catch (error) {
        // Fall back to an approximate text width.
      }
      let labelTop = top - textSize - padding * 2;
      if (labelTop < 0) labelTop = top;
      const labelRect: common2D.Rect = {
        left,
        top: labelTop,
        right: Math.min(bitmapWidth, left + textWidth + padding * 2),
        bottom: labelTop + textSize + padding * 2,
      };
      canvas.attachBrush(labelBg);
      canvas.drawRoundRect(new drawing.RoundRect(labelRect, padding, padding));
      canvas.detachBrush();
      canvas.attachBrush(labelText);
      try {
        const blob = drawing.TextBlob.makeFromString(
          label,
          font,
          drawing.TextEncoding.TEXT_ENCODING_UTF8,
        );
        canvas.drawTextBlob(blob, labelRect.left + padding, labelRect.bottom - padding);
      } catch (error) {
        // Label text is best-effort; boxes are already drawn.
      }
      canvas.detachBrush();
    }
  }

  private async encode(pixelMap: image.PixelMap, quality: number): Promise<ScreenshotData> {
    const info = pixelMap.getImageInfoSync();
    const packer = image.createImagePacker();
    try {
      const options: image.PackingOption = {
        format: 'image/jpeg',
        quality,
      };
      const data = await packer.packToData(pixelMap, options);
      return {
        base64: new util.Base64Helper().encodeToStringSync(new Uint8Array(data)),
        width: info.size.width,
        height: info.size.height,
        mimeType: 'image/jpeg',
      };
    } finally {
      await packer.release().catch(() => {});
    }
  }

  private errorMessage(error: Object): string {
    if (error instanceof Error) return error.message;
    if (error !== null && typeof error === 'object') {
      const record = error as Record<string, Object>;
      const message = record['message'];
      const code = record['code'];
      if (typeof message === 'string') {
        return typeof code === 'number' ? `${message} (${code})` : message;
      }
    }
    return String(error);
  }
}

export const screenshotService: ScreenshotService = new ScreenshotService();
