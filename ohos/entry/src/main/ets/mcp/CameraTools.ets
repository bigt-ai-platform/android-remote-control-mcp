import { camera } from '@kit.CameraKit';
import { media } from '@kit.MediaKit';
import { fileIo } from '@kit.CoreFileKit';
import {
  addProp,
  ArgReader,
  arr,
  bool,
  errorResult,
  integer,
  JsonSchema,
  messageOf,
  schemaObject,
  str,
  textContent,
  toToolSchema,
  ToolHandler,
  untrustedImageResult,
  untrustedTextResult,
} from './ToolTypes';
import { CallToolResult, ToolDefinition } from '../data/Models';
import { appRuntime } from '../data/AppRuntime';
import { base64Encode, resolveLocationPath, validateLocationEntryType, writeBytesFile } from '../services/FileService';

interface CameraJson {
  camera_id: string;
  facing: string;
  has_flash: boolean;
  supports_photo: boolean;
  supports_video: boolean;
}

interface PhotoResolutionJson {
  width: number;
  height: number;
  megapixels: number;
  aspect_ratio: string;
}

interface VideoResolutionJson {
  width: number;
  height: number;
  aspect_ratio: string;
  quality: string;
}

class ParsedResolution {
  width: number;
  height: number;

  constructor(width: number, height: number) {
    this.width = width;
    this.height = height;
  }
}

function gcd(a: number, b: number): number {
  let x = a;
  let y = b;
  while (y !== 0) {
    const t = x % y;
    x = y;
    y = t;
  }
  return x;
}

function aspectRatio(width: number, height: number): string {
  const d = gcd(width, height);
  return `${width / d}:${height / d}`;
}

function qualityLabel(width: number, height: number): string {
  const max = Math.max(width, height);
  const min = Math.min(width, height);
  if (max >= 3840) return '4K';
  if (max >= 2560) return 'QHD';
  if (max >= 1920 && min >= 1080) return 'FHD';
  if (max >= 1280 && min >= 720) return 'HD';
  return `${width}x${height}`;
}

function chooseProfile(profiles: Array<camera.Profile>, requested: ParsedResolution | undefined, capTake: boolean): camera.Profile {
  if (profiles.length === 0) {
    throw new Error('Action failed: camera supports no photo resolutions');
  }
  if (requested !== undefined) {
    for (let i = 0; i < profiles.length; i++) {
      if (profiles[i].size.width === requested.width && profiles[i].size.height === requested.height) {
        return profiles[i];
      }
    }
    throw new Error(`resolution: ${requested.width}x${requested.height} is not supported by this camera`);
  }
  const targetWidth = 1280;
  const targetHeight = 720;
  const candidates: Array<camera.Profile> = [];
  for (let i = 0; i < profiles.length; i++) {
    const p = profiles[i];
    if (capTake && (p.size.width > 1920 || p.size.height > 1080)) {
      continue;
    }
    candidates.push(p);
  }
  const pool = candidates.length > 0 ? candidates : profiles;
  let best = pool[0];
  let bestScore = Number.MAX_SAFE_INTEGER;
  for (let i = 0; i < pool.length; i++) {
    const p = pool[i];
    const score = Math.abs(p.size.width - targetWidth) + Math.abs(p.size.height - targetHeight);
    if (score < bestScore) {
      bestScore = score;
      best = p;
    }
  }
  return best;
}

export class CameraTools {
  register(handlers: Array<ToolHandler>): void {
    this.addTool(handlers, 'list_cameras', 'Lists the cameras available on the device.', schemaObject(), async () => {
      const manager = camera.getCameraManager(appRuntime.requireContext());
      let devices: Array<camera.CameraDevice>;
      try {
        devices = manager.getSupportedCameras();
      } catch (error) {
        throw new Error(`Action failed: cameras could not be listed (${messageOf(error as Object)})`);
      }
      const result: Array<CameraJson> = [];
      for (let i = 0; i < devices.length; i++) {
        const device = devices[i];
        let facing = 'unspecified';
        if (device.cameraPosition === camera.CameraPosition.CAMERA_POSITION_BACK) facing = 'back';
        else if (device.cameraPosition === camera.CameraPosition.CAMERA_POSITION_FRONT) facing = 'front';
        let supportsPhoto = true;
        let supportsVideo = true;
        try {
          const photoCap = manager.getSupportedOutputCapability(device, camera.SceneMode.NORMAL_PHOTO);
          supportsPhoto = photoCap.photoProfiles.length > 0;
        } catch (error) {
          supportsPhoto = false;
        }
        try {
          const videoCap = manager.getSupportedOutputCapability(device, camera.SceneMode.NORMAL_VIDEO);
          supportsVideo = videoCap.videoProfiles.length > 0;
        } catch (error) {
          supportsVideo = false;
        }
        result.push({
          camera_id: device.cameraId,
          facing,
          has_flash: facing === 'back',
          supports_photo: supportsPhoto,
          supports_video: supportsVideo,
        });
      }
      return untrustedTextResult(JSON.stringify(result));
    });

    const photoResSchema = schemaObject();
    addProp(photoResSchema, 'camera_id', str('Camera id.'), true);
    this.addTool(handlers, 'list_camera_photo_resolutions', 'Lists photo resolutions for a camera.', photoResSchema, async (args) => {
      const reader = new ArgReader(args);
      const cameraId = reader.requireString('camera_id');
      const manager = camera.getCameraManager(appRuntime.requireContext());
      const device = this.findCamera(manager, cameraId);
      const capability = manager.getSupportedOutputCapability(device, camera.SceneMode.NORMAL_PHOTO);
      const result: Array<PhotoResolutionJson> = [];
      const seen = new Set<string>();
      for (let i = 0; i < capability.photoProfiles.length; i++) {
        const size = capability.photoProfiles[i].size;
        const key = `${size.width}x${size.height}`;
        if (seen.has(key)) continue;
        seen.add(key);
        result.push({
          width: size.width,
          height: size.height,
          megapixels: Math.round((size.width * size.height) / 100000) / 10,
          aspect_ratio: aspectRatio(size.width, size.height),
        });
      }
      return untrustedTextResult(JSON.stringify(result));
    });

    const videoResSchema = schemaObject();
    addProp(videoResSchema, 'camera_id', str('Camera id.'), true);
    this.addTool(handlers, 'list_camera_video_resolutions', 'Lists video resolutions for a camera.', videoResSchema, async (args) => {
      const reader = new ArgReader(args);
      const cameraId = reader.requireString('camera_id');
      const manager = camera.getCameraManager(appRuntime.requireContext());
      const device = this.findCamera(manager, cameraId);
      const capability = manager.getSupportedOutputCapability(device, camera.SceneMode.NORMAL_VIDEO);
      const result: Array<VideoResolutionJson> = [];
      const seen = new Set<string>();
      for (let i = 0; i < capability.videoProfiles.length; i++) {
        const size = capability.videoProfiles[i].size;
        const key = `${size.width}x${size.height}`;
        if (seen.has(key)) continue;
        seen.add(key);
        result.push({
          width: size.width,
          height: size.height,
          aspect_ratio: aspectRatio(size.width, size.height),
          quality: qualityLabel(size.width, size.height),
        });
      }
      return untrustedTextResult(JSON.stringify(result));
    });

    const takeSchema = this.captureSchema(false);
    this.addTool(handlers, 'take_camera_photo', 'Takes a photo and returns it as a JPEG image.', takeSchema, async (args) => {
      const reader = new ArgReader(args);
      const cameraId = reader.requireString('camera_id');
      const resolution = this.parseResolution(reader.optionalStringOrUndefined('resolution'));
      const quality = reader.optionalInt('quality', 80);
      if (quality < 1 || quality > 100) throw new Error('quality: must be between 1 and 100');
      const flash = reader.optionalString('flash_mode', 'auto');
      this.validateFlashMode(flash);
      const bytes = await this.capturePhoto(cameraId, resolution, flash, true);
      return untrustedImageResult(base64Encode(bytes), 'image/jpeg');
    });

    const saveSchema = this.captureSchema(true);
    addProp(saveSchema, 'location_id', str('Storage location id.'), true);
    addProp(saveSchema, 'path', str('File to create inside the location.'), true);
    this.addTool(handlers, 'save_camera_photo', 'Takes a photo and saves it to a file of a storage location.', saveSchema, async (args) => {
      const reader = new ArgReader(args);
      const cameraId = reader.requireString('camera_id');
      const resolution = this.parseResolution(reader.optionalStringOrUndefined('resolution'));
      const quality = reader.optionalInt('quality', 80);
      if (quality < 1 || quality > 100) throw new Error('quality: must be between 1 and 100');
      const flash = reader.optionalString('flash_mode', 'auto');
      this.validateFlashMode(flash);
      const locationId = reader.requireString('location_id');
      const path = reader.requireString('path');
      const full = resolveLocationPath(locationId, path);
      validateLocationEntryType(locationId, path);
      const bytes = await this.capturePhoto(cameraId, resolution, flash, false);
      writeBytesFile(full, bytes);
      return textContent(`Photo saved successfully: ${path} (${bytes.byteLength} bytes)`);
    });

    const videoSchema = this.captureSchema(true);
    addProp(videoSchema, 'location_id', str('Storage location id.'), true);
    addProp(videoSchema, 'path', str('File to create inside the location.'), true);
    addProp(videoSchema, 'duration', integer('Length of the video in seconds.', 1, 30), true);
    addProp(videoSchema, 'audio', bool('Records sound.'), false);
    this.addTool(handlers, 'save_camera_video', 'Records a video and saves it to a file of a storage location.', videoSchema, async (args) => {
      const reader = new ArgReader(args);
      const cameraId = reader.requireString('camera_id');
      const resolution = this.parseResolution(reader.optionalStringOrUndefined('resolution'));
      const locationId = reader.requireString('location_id');
      const path = reader.requireString('path');
      const full = resolveLocationPath(locationId, path);
      validateLocationEntryType(locationId, path);
      const duration = reader.requireInt('duration');
      if (duration < 1 || duration > 30) throw new Error('duration: must be between 1 and 30');
      const audio = reader.optionalBool('audio', true);
      if (reader.has('quality')) {
        const quality = reader.optionalInt('quality', 80);
        if (quality < 1 || quality > 100) throw new Error('quality: must be between 1 and 100');
      }
      const flash = reader.optionalString('flash_mode', 'auto');
      this.validateFlashMode(flash);
      const bytes = await this.recordVideo(cameraId, resolution, flash, duration, audio, full);
      return textContent(`Video saved successfully: ${path} (${bytes} bytes)`);
    });
  }

  private chooseVideoProfile(
    profiles: Array<camera.VideoProfile>,
    requested: ParsedResolution | undefined,
  ): camera.VideoProfile {
    if (profiles.length === 0) {
      throw new Error('Action failed: camera supports no video resolutions');
    }
    if (requested !== undefined) {
      for (let i = 0; i < profiles.length; i++) {
        if (profiles[i].size.width === requested.width && profiles[i].size.height === requested.height) {
          return profiles[i];
        }
      }
      throw new Error(`resolution: ${requested.width}x${requested.height} is not supported by this camera`);
    }
    const candidates: Array<camera.VideoProfile> = [];
    for (let i = 0; i < profiles.length; i++) {
      const p = profiles[i];
      if (p.size.width <= 1920 && p.size.height <= 1080) {
        candidates.push(p);
      }
    }
    const pool = candidates.length > 0 ? candidates : profiles;
    let best = pool[0];
    let bestScore = Number.MAX_SAFE_INTEGER;
    for (let i = 0; i < pool.length; i++) {
      const p = pool[i];
      const score = Math.abs(p.size.width - 1280) + Math.abs(p.size.height - 720);
      if (score < bestScore) {
        bestScore = score;
        best = p;
      }
    }
    return best;
  }

  private async recordVideo(
    cameraId: string,
    resolution: ParsedResolution | undefined,
    flashMode: string,
    durationSeconds: number,
    audio: boolean,
    filePath: string,
  ): Promise<number> {
    const manager = camera.getCameraManager(appRuntime.requireContext());
    const device = this.findCamera(manager, cameraId);
    const capability = manager.getSupportedOutputCapability(device, camera.SceneMode.NORMAL_VIDEO);
    const profile = this.chooseVideoProfile(capability.videoProfiles, resolution);
    const width = profile.size.width;
    const height = profile.size.height;
    let fps = 30;
    try {
      const range = profile.frameRateRange;
      fps = Math.max(range.min, Math.min(range.max, 30));
    } catch (error) {
      fps = 30;
    }
    const file = fileIo.openSync(
      filePath,
      fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC,
    );
    let recorder: media.AVRecorder | undefined = undefined;
    let cameraInput: camera.CameraInput | undefined = undefined;
    let videoOutput: camera.VideoOutput | undefined = undefined;
    let session: camera.VideoSession | undefined = undefined;
    let recording = false;
    let videoStarted = false;
    try {
      recorder = await media.createAVRecorder();
      const recorderProfile: media.AVRecorderProfile = {
        fileFormat: media.ContainerFormatType.CFT_MPEG_4,
        videoBitrate: Math.max(1000000, Math.min(100000000, width * height * 3)),
        videoCodec: media.CodecMimeType.VIDEO_AVC,
        videoFrameWidth: width,
        videoFrameHeight: height,
        videoFrameRate: fps,
      };
      if (audio) {
        recorderProfile.audioBitrate = 128000;
        recorderProfile.audioChannels = 2;
        recorderProfile.audioCodec = media.CodecMimeType.AUDIO_AAC;
        recorderProfile.audioSampleRate = 48000;
      }
      const config: media.AVRecorderConfig = {
        videoSourceType: media.VideoSourceType.VIDEO_SOURCE_TYPE_SURFACE_YUV,
        profile: recorderProfile,
        url: `fd://${file.fd}`,
        maxDuration: durationSeconds,
      };
      if (audio) {
        config.audioSourceType = media.AudioSourceType.AUDIO_SOURCE_TYPE_MIC;
      }
      await recorder.prepare(config);
      const surfaceId = await recorder.getInputSurface();
      cameraInput = manager.createCameraInput(device);
      await cameraInput.open();
      videoOutput = manager.createVideoOutput(profile, surfaceId);
      session = manager.createSession<camera.VideoSession>(camera.SceneMode.NORMAL_VIDEO);
      session.beginConfig();
      session.addInput(cameraInput);
      session.addOutput(videoOutput);
      await session.commitConfig();
      const flash = flashMode === 'off'
        ? camera.FlashMode.FLASH_MODE_CLOSE
        : flashMode === 'on'
          ? camera.FlashMode.FLASH_MODE_OPEN
          : camera.FlashMode.FLASH_MODE_AUTO;
      try {
        if (session.hasFlash() && session.isFlashModeSupported(flash)) {
          session.setFlashMode(flash);
        }
      } catch (error) {
        // Flash is unavailable while recording.
      }
      await session.start();
      await videoOutput.start();
      videoStarted = true;
      await recorder.start();
      recording = true;
      await new Promise<void>((resolve) => {
        setTimeout(() => resolve(), durationSeconds * 1000);
      });
      if (recording) {
        await recorder.stop();
        recording = false;
      }
      if (videoStarted) {
        await videoOutput.stop();
        videoStarted = false;
      }
      const stat = fileIo.statSync(filePath);
      return stat.size;
    } catch (error) {
      if (error instanceof Error && error.message.startsWith('Action failed:')) {
        throw error;
      }
      const msg = messageOf(error as Object);
      if (msg.toLowerCase().includes('permission') || msg.includes('201')) {
        throw new Error('Permission denied: Camera or microphone permission is not granted');
      }
      throw new Error(`Action failed: video recording failed (${msg})`);
    } finally {
      try {
        if (recording && recorder !== undefined) {
          await recorder.stop();
        }
      } catch (error) {
        // Recorder was already stopped.
      }
      try {
        if (videoStarted && videoOutput !== undefined) {
          await videoOutput.stop();
        }
      } catch (error) {
        // Video output was already stopped.
      }
      try {
        if (session !== undefined) {
          await session.stop();
          await session.release();
        }
      } catch (error) {
        // Session was already released.
      }
      try {
        if (videoOutput !== undefined) {
          await videoOutput.release();
        }
      } catch (error) {
        // Output was already released.
      }
      try {
        if (cameraInput !== undefined) {
          await cameraInput.close();
        }
      } catch (error) {
        // Input was already closed.
      }
      try {
        if (recorder !== undefined) {
          await recorder.release();
        }
      } catch (error) {
        // Recorder was already released.
      }
      try {
        fileIo.closeSync(file.fd);
      } catch (error) {
        // Descriptor was already closed.
      }
    }
  }

  private captureSchema(includeSave: boolean): JsonSchema {
    const schema = schemaObject();
    addProp(schema, 'camera_id', str('Camera id.'), true);
    addProp(schema, 'resolution', str('Resolution as WIDTHxHEIGHT.'), false);
    addProp(schema, 'quality', integer('JPEG quality of a photo.', 1, 100), false);
    addProp(schema, 'flash_mode', str('Flash mode.', ['off', 'on', 'auto']), false);
    if (includeSave) {
      // Location and path are added by callers when needed.
    }
    return schema;
  }

  private findCamera(manager: camera.CameraManager, cameraId: string): camera.CameraDevice {
    const devices = manager.getSupportedCameras();
    for (let i = 0; i < devices.length; i++) {
      if (devices[i].cameraId === cameraId) {
        return devices[i];
      }
    }
    throw new Error(`Action failed: camera '${cameraId}' does not exist`);
  }

  private parseResolution(value: string | undefined): ParsedResolution | undefined {
    if (value === undefined) {
      return undefined;
    }
    const match = /^([0-9]+)x([0-9]+)$/.exec(value);
    if (match === null) {
      throw new Error('resolution: expected WIDTHxHEIGHT');
    }
    const width = Number.parseInt(match[1], 10);
    const height = Number.parseInt(match[2], 10);
    if (width <= 0 || height <= 0) {
      throw new Error('resolution: expected positive WIDTHxHEIGHT');
    }
    return new ParsedResolution(width, height);
  }

  private validateFlashMode(mode: string): void {
    if (mode !== 'off' && mode !== 'on' && mode !== 'auto') {
      throw new Error('flash_mode: must be off, on or auto');
    }
  }

  private async capturePhoto(cameraId: string, resolution: ParsedResolution | undefined, flashMode: string, capTake: boolean): Promise<ArrayBuffer> {
    const manager = camera.getCameraManager(appRuntime.requireContext());
    const device = this.findCamera(manager, cameraId);
    const capability = manager.getSupportedOutputCapability(device, camera.SceneMode.NORMAL_PHOTO);
    const profile = chooseProfile(capability.photoProfiles, resolution, capTake);
    let cameraInput: camera.CameraInput | undefined = undefined;
    let photoOutput: camera.PhotoOutput | undefined = undefined;
    let session: camera.PhotoSession | undefined = undefined;
    try {
      cameraInput = manager.createCameraInput(device);
      await cameraInput.open();
      photoOutput = manager.createPhotoOutput(profile);
      session = manager.createSession<camera.PhotoSession>(camera.SceneMode.NORMAL_PHOTO);
      session.beginConfig();
      session.addInput(cameraInput);
      session.addOutput(photoOutput);
      await session.commitConfig();
      const flash = flashMode === 'off'
        ? camera.FlashMode.FLASH_MODE_CLOSE
        : flashMode === 'on'
          ? camera.FlashMode.FLASH_MODE_OPEN
          : camera.FlashMode.FLASH_MODE_AUTO;
      try {
        if (session.hasFlash() && session.isFlashModeSupported(flash)) {
          session.setFlashMode(flash);
        }
      } catch (error) {
        // Flash remains at its default mode.
      }
      await session.start();
      const photo = await new Promise<camera.Photo>((resolve, reject) => {
        let done = false;
        const timer = setTimeout(() => {
          if (!done) {
            done = true;
            reject(new Error('Action failed: photo capture timed out'));
          }
        }, 15000);
        photoOutput?.on('photoAvailable', (err: Object, data: camera.Photo) => {
          if (done) {
            return;
          }
          done = true;
          clearTimeout(timer);
          if (err) {
            reject(new Error(`Action failed: photo capture failed (${messageOf(err)})`));
          } else {
            resolve(data);
          }
        });
        photoOutput?.capture().catch((error: Object) => {
          if (!done) {
            done = true;
            clearTimeout(timer);
            reject(new Error(`Action failed: photo capture failed (${messageOf(error)})`));
          }
        });
      });
      const bufferData = photo.main.getBufferData();
      if (bufferData === null || bufferData.byteBuffer.byteLength === 0) {
        throw new Error('Action failed: photo data is empty');
      }
      const result = bufferData.byteBuffer.slice(0);
      try {
        await photo.release();
      } catch (error) {
        // Photo was already released.
      }
      return result;
    } catch (error) {
      if (error instanceof Error && error.message.startsWith('Action failed:')) {
        throw error;
      }
      const msg = messageOf(error as Object);
      if (msg.toLowerCase().includes('permission') || msg.includes('201')) {
        throw new Error('Permission denied: Camera permission is not granted');
      }
      throw new Error(`Action failed: photo capture failed (${msg})`);
    } finally {
      try {
        if (session !== undefined) {
          await session.stop();
          await session.release();
        }
      } catch (error) {
        // Session already stopped.
      }
      try {
        if (photoOutput !== undefined) {
          await photoOutput.release();
        }
      } catch (error) {
        // Output already released.
      }
      try {
        if (cameraInput !== undefined) {
          await cameraInput.close();
        }
      } catch (error) {
        // Input already closed.
      }
    }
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
