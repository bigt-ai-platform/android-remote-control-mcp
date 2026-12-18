import { Environment, fileIo } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { appRuntime } from '../data/AppRuntime';

export interface StorageLocation {
  id: string;
  name: string;
  path: string;
  description: string;
  available_bytes: number | null;
  allow_read: boolean;
  allow_write: boolean;
  allow_delete: boolean;
  access_level: string;
}

interface LocationSpec {
  id: string;
  name: string;
  folder: string;
  description: string;
}

export const MAX_FILE_SIZE = 50 * 1024 * 1024;

const LOCATION_SPECS: Array<LocationSpec> = [
  { id: 'builtin:downloads', name: 'Download', folder: 'Download', description: 'Download folder' },
  { id: 'builtin:pictures', name: 'Pictures', folder: 'Pictures', description: 'Pictures folder' },
  { id: 'builtin:movies', name: 'Movies', folder: 'Movies', description: 'Movies folder' },
  { id: 'builtin:music', name: 'Music', folder: 'Music', description: 'Music folder' },
  { id: 'builtin:dcim', name: 'DCIM', folder: 'DCIM', description: 'Camera folder' },
  { id: 'builtin:recordings', name: 'Recordings', folder: 'Recordings', description: 'Recordings folder' },
];

export function storageRoot(): string {
  return appRuntime.requireContext().filesDir;
}

export function locationRoot(locationId: string): string {
  if (locationId === 'builtin:downloads') {
    try {
      const downloadDir = Environment.getUserDownloadDir();
      if (downloadDir.length > 0) {
        return downloadDir;
      }
    } catch (error) {
      // Fall back to the app sandbox when the pre-authorized Download folder is unavailable.
    }
  }
  for (let i = 0; i < LOCATION_SPECS.length; i++) {
    if (LOCATION_SPECS[i].id === locationId) {
      return `${storageRoot()}/${LOCATION_SPECS[i].folder}`;
    }
  }
  throw new Error('location_id not found');
}

export function listStorageLocations(): Array<StorageLocation> {
  const result: Array<StorageLocation> = [];
  for (let i = 0; i < LOCATION_SPECS.length; i++) {
    const spec = LOCATION_SPECS[i];
    const root = locationRoot(spec.id);
    try {
      if (!fileIo.accessSync(root)) {
        fileIo.mkdirSync(root, true);
      }
    } catch (error) {
      // The folder will be created on first write.
    }
    result.push({
      id: spec.id,
      name: spec.name,
      path: root,
      description: spec.description,
      available_bytes: null,
      allow_read: true,
      allow_write: true,
      allow_delete: true,
      access_level: 'full',
    });
  }
  return result;
}

export function normalizeRelativePath(path: string): string {
  if (path.length === 0) {
    return '';
  }
  if (path.startsWith('/')) {
    throw new Error('path: must be relative to the location root');
  }
  const parts = path.split('/');
  const clean: Array<string> = [];
  for (let i = 0; i < parts.length; i++) {
    const part = parts[i];
    if (part.length === 0 || part === '.') {
      continue;
    }
    if (part === '..') {
      throw new Error('path: must not contain ..');
    }
    clean.push(part);
  }
  return clean.join('/');
}

export function resolveLocationPath(locationId: string, relativePath: string): string {
  const root = locationRoot(locationId);
  const normalized = normalizeRelativePath(relativePath);
  if (normalized.length === 0) {
    return root;
  }
  return `${root}/${normalized}`;
}

export function ensureParentDirectory(filePath: string): void {
  const index = filePath.lastIndexOf('/');
  if (index <= 0) {
    return;
  }
  const parent = filePath.substring(0, index);
  try {
    if (!fileIo.accessSync(parent)) {
      fileIo.mkdirSync(parent, true);
    }
  } catch (error) {
    throw new Error(`Action failed: parent directory could not be created (${String(error)})`);
  }
}

export function readTextFile(filePath: string): string {
  const stat = fileIo.statSync(filePath);
  if (stat.isDirectory()) {
    throw new Error('Action failed: path is a folder');
  }
  if (stat.size > MAX_FILE_SIZE) {
    throw new Error('Action failed: file is larger than the size limit');
  }
  if (stat.size === 0) {
    return '';
  }
  const buffer = new ArrayBuffer(stat.size);
  const fd = fileIo.openSync(filePath, fileIo.OpenMode.READ_ONLY);
  try {
    let offset = 0;
    while (offset < stat.size) {
      const read = fileIo.readSync(fd.fd, buffer, { offset: offset, length: stat.size - offset });
      if (read <= 0) {
        break;
      }
      offset += read;
    }
  } finally {
    fileIo.closeSync(fd.fd);
  }
  return util.TextDecoder.create('utf-8').decodeToString(new Uint8Array(buffer));
}

export function readBytesFile(filePath: string): ArrayBuffer {
  const stat = fileIo.statSync(filePath);
  if (stat.isDirectory()) {
    throw new Error('Action failed: path is a folder');
  }
  if (stat.size > MAX_FILE_SIZE) {
    throw new Error('Action failed: file is larger than the size limit');
  }
  const buffer = new ArrayBuffer(stat.size);
  const fd = fileIo.openSync(filePath, fileIo.OpenMode.READ_ONLY);
  try {
    let offset = 0;
    while (offset < stat.size) {
      const read = fileIo.readSync(fd.fd, buffer, { offset: offset, length: stat.size - offset });
      if (read <= 0) {
        break;
      }
      offset += read;
    }
  } finally {
    fileIo.closeSync(fd.fd);
  }
  return buffer;
}

export function writeBytesFile(filePath: string, data: ArrayBuffer): void {
  if (data.byteLength > MAX_FILE_SIZE) {
    throw new Error('Action failed: file is larger than the size limit');
  }
  ensureParentDirectory(filePath);
  const fd = fileIo.openSync(filePath, fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
  try {
    let offset = 0;
    while (offset < data.byteLength) {
      const written = fileIo.writeSync(fd.fd, data.slice(offset), { offset: offset });
      if (written <= 0) {
        break;
      }
      offset += written;
    }
  } finally {
    fileIo.closeSync(fd.fd);
  }
}

export function writeTextFile(filePath: string, content: string): void {
  if (content.length === 0) {
    writeBytesFile(filePath, new ArrayBuffer(0));
    return;
  }
  const bytes = new util.TextEncoder().encodeInto(content);
  const copy = bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength);
  writeBytesFile(filePath, copy);
}

export function appendTextFile(filePath: string, content: string): void {
  if (!fileIo.accessSync(filePath)) {
    throw new Error('Action failed: file does not exist');
  }
  const stat = fileIo.statSync(filePath);
  if (stat.isDirectory()) {
    throw new Error('Action failed: path is a folder');
  }
  if (content.length === 0) {
    return;
  }
  const bytes = new util.TextEncoder().encodeInto(content);
  if (stat.size + bytes.byteLength > MAX_FILE_SIZE) {
    throw new Error('Action failed: file is larger than the size limit');
  }
  ensureParentDirectory(filePath);
  const fd = fileIo.openSync(filePath, fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.CREATE | fileIo.OpenMode.APPEND);
  try {
    fileIo.writeSync(fd.fd, bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength));
  } finally {
    fileIo.closeSync(fd.fd);
  }
}

export function deleteFile(filePath: string): void {
  if (!fileIo.accessSync(filePath)) {
    throw new Error('Action failed: file does not exist');
  }
  const stat = fileIo.statSync(filePath);
  if (stat.isDirectory()) {
    throw new Error('Action failed: target is a folder');
  }
  fileIo.unlinkSync(filePath);
}

export function validateLocationEntryType(locationId: string, relativePath: string): void {
  if (locationId === 'builtin:downloads') {
    return;
  }
  const lower = relativePath.toLowerCase();
  const dot = lower.lastIndexOf('.');
  const ext = dot >= 0 ? lower.substring(dot + 1) : '';
  const images = ['jpg', 'jpeg', 'png', 'gif', 'webp', 'bmp', 'heic', 'heif'];
  const videos = ['mp4', 'mov', 'mkv', 'webm', '3gp', 'm4v'];
  const audios = ['mp3', 'wav', 'aac', 'm4a', 'ogg', 'flac', 'amr'];
  let allowed: Array<string> = [];
  let label = '';
  if (locationId === 'builtin:pictures' || locationId === 'builtin:dcim') {
    allowed = images.concat(videos);
    label = 'images and videos';
  } else if (locationId === 'builtin:movies') {
    allowed = videos;
    label = 'videos';
  } else if (locationId === 'builtin:music' || locationId === 'builtin:recordings') {
    allowed = audios;
    label = 'audio files';
  } else {
    return;
  }
  if (!allowed.includes(ext)) {
    throw new Error(`Action failed: this location only accepts ${label}`);
  }
}

export function mimeTypeForName(name: string): string | null {
  const lower = name.toLowerCase();
  if (lower.endsWith('.txt') || lower.endsWith('.log')) return 'text/plain';
  if (lower.endsWith('.json')) return 'application/json';
  if (lower.endsWith('.md')) return 'text/markdown';
  if (lower.endsWith('.html') || lower.endsWith('.htm')) return 'text/html';
  if (lower.endsWith('.css')) return 'text/css';
  if (lower.endsWith('.js')) return 'application/javascript';
  if (lower.endsWith('.jpg') || lower.endsWith('.jpeg')) return 'image/jpeg';
  if (lower.endsWith('.png')) return 'image/png';
  if (lower.endsWith('.gif')) return 'image/gif';
  if (lower.endsWith('.webp')) return 'image/webp';
  if (lower.endsWith('.mp4')) return 'video/mp4';
  if (lower.endsWith('.mp3')) return 'audio/mpeg';
  if (lower.endsWith('.pdf')) return 'application/pdf';
  if (lower.endsWith('.zip')) return 'application/zip';
  return null;
}

export function base64Encode(data: ArrayBuffer): string {
  return new util.Base64Helper().encodeToStringSync(new Uint8Array(data));
}

export function base64Decode(text: string): Uint8Array {
  return new util.Base64Helper().decodeSync(text);
}
