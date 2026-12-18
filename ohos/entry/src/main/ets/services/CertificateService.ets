import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { util } from '@kit.ArkTS';

function concatBytes(parts: Array<Uint8Array>): Uint8Array {
  let length = 0;
  for (let i = 0; i < parts.length; i++) {
    length += parts[i].length;
  }
  const result = new Uint8Array(length);
  let offset = 0;
  for (let i = 0; i < parts.length; i++) {
    result.set(parts[i], offset);
    offset += parts[i].length;
  }
  return result;
}

function lengthBytes(length: number): Uint8Array {
  if (length < 0x80) {
    return new Uint8Array([length]);
  }
  const bytes: Array<number> = [];
  let value = length;
  while (value > 0) {
    bytes.unshift(value & 0xff);
    value = Math.floor(value / 256);
  }
  bytes.unshift(0x80 | bytes.length);
  return new Uint8Array(bytes);
}

function der(tag: number, content: Uint8Array): Uint8Array {
  return concatBytes([new Uint8Array([tag]), lengthBytes(content.length), content]);
}

function derSequence(parts: Array<Uint8Array>): Uint8Array {
  return der(0x30, concatBytes(parts));
}

function derSet(parts: Array<Uint8Array>): Uint8Array {
  return der(0x31, concatBytes(parts));
}

function derInteger(bytes: Uint8Array): Uint8Array {
  let start = 0;
  while (start < bytes.length - 1 && bytes[start] === 0) {
    start++;
  }
  let content = bytes.slice(start);
  if (content.length === 0) {
    content = new Uint8Array([0]);
  }
  if ((content[0] & 0x80) !== 0) {
    content = concatBytes([new Uint8Array([0]), content]);
  }
  return der(0x02, content);
}

function derOid(contentBytes: Array<number>): Uint8Array {
  return der(0x06, new Uint8Array(contentBytes));
}

function derUtf8(text: string): Uint8Array {
  return der(0x0c, new util.TextEncoder().encodeInto(text));
}

function derIa5(text: string): Uint8Array {
  const bytes = new Uint8Array(text.length);
  for (let i = 0; i < text.length; i++) {
    bytes[i] = text.charCodeAt(i) & 0x7f;
  }
  return der(0x16, bytes);
}

function derOctetString(content: Uint8Array): Uint8Array {
  return der(0x04, content);
}

function derBitString(content: Uint8Array, unusedBits: number = 0): Uint8Array {
  return der(0x03, concatBytes([new Uint8Array([unusedBits]), content]));
}

function derExplicit(tagNumber: number, content: Uint8Array): Uint8Array {
  return der(0xa0 | tagNumber, content);
}

function pad2(value: number): string {
  return value < 10 ? `0${value}` : `${value}`;
}

function utcTime(date: Date): Uint8Array {
  const year = date.getUTCFullYear() % 100;
  const text = `${pad2(year)}${pad2(date.getUTCMonth() + 1)}${pad2(date.getUTCDate())}` +
    `${pad2(date.getUTCHours())}${pad2(date.getUTCMinutes())}${pad2(date.getUTCSeconds())}Z`;
  return der(0x17, new util.TextEncoder().encodeInto(text));
}

function name(cn: string): Uint8Array {
  const attribute = derSequence([
    derOid([0x55, 0x04, 0x03]),
    derUtf8(cn),
  ]);
  return derSequence([derSet([attribute])]);
}

function randomSerial(): Uint8Array {
  const random = cryptoFramework.createRandom().generateRandomSync(16).data;
  const bytes = new Uint8Array(16);
  bytes.set(random);
  bytes[0] = bytes[0] & 0x7f;
  if (bytes[0] === 0) {
    bytes[0] = 1;
  }
  return bytes;
}

function pemWrap(label: string, derBytes: Uint8Array): string {
  const base64 = new util.Base64Helper().encodeToStringSync(derBytes, util.Type.BASIC);
  const lines: Array<string> = [];
  for (let i = 0; i < base64.length; i += 64) {
    lines.push(base64.substring(i, i + 64));
  }
  return `-----BEGIN ${label}-----\n${lines.join('\n')}\n-----END ${label}-----`;
}

function pemBody(pem: string): Uint8Array {
  const lines = pem.split('\n').filter((line: string) => !line.startsWith('-----'));
  return new util.Base64Helper().decodeSync(lines.join('').trim(), util.Type.BASIC);
}

function ipv4Bytes(address: string): Uint8Array {
  const parts = address.split('.');
  const bytes = new Uint8Array(4);
  for (let i = 0; i < 4; i++) {
    bytes[i] = Number.parseInt(parts[i], 10) & 0xff;
  }
  return bytes;
}

function isIpv4(value: string): boolean {
  return /^(?:\d{1,3}\.){3}\d{1,3}$/.test(value);
}

export interface GeneratedCertificate {
  certificatePem: string;
  privateKeyPem: string;
}

export async function generateSelfSignedCertificate(hostname: string): Promise<GeneratedCertificate> {
  const generator = cryptoFramework.createAsyKeyGenerator('RSA2048');
  const keyPair = await generator.generateKeyPair();
  const publicKeyPem = keyPair.pubKey.getEncodedPem('X509');
  const spki = pemBody(publicKeyPem);
  const privateKeyPem = keyPair.priKey.getEncodedPem('PKCS1');

  const sha256WithRsa = derSequence([
    derOid([0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x0b]),
    der(0x05, new Uint8Array(0)),
  ]);

  const now = new Date();
  const notBefore = new Date(now.getTime() - 24 * 60 * 60 * 1000);
  const notAfter = new Date(now.getTime() + 730 * 24 * 60 * 60 * 1000);

  const subject = name(hostname);
  const algId = sha256WithRsa;

  const criticalTrue = der(0x01, new Uint8Array([0xff]));
  const basicConstraints = derSequence([
    derOid([0x55, 0x1d, 0x13]),
    criticalTrue,
    derOctetString(derSequence([])),
  ]);
  const keyUsage = derSequence([
    derOid([0x55, 0x1d, 0x0f]),
    criticalTrue,
    derOctetString(derBitString(new Uint8Array([0x80]), 7)),
  ]);
  const extKeyUsage = derSequence([
    derOid([0x55, 0x1d, 0x25]),
    derOctetString(derSequence([derOid([0x2b, 0x06, 0x01, 0x05, 0x05, 0x07, 0x03, 0x01])])),
  ]);

  const altNames: Array<Uint8Array> = [];
  altNames.push(der(0x82, new util.TextEncoder().encodeInto(hostname)));
  if (hostname !== 'localhost') {
    altNames.push(der(0x82, new util.TextEncoder().encodeInto('localhost')));
  }
  if (!isIpv4(hostname)) {
    altNames.push(der(0x87, ipv4Bytes('127.0.0.1')));
  }
  const subjectAltName = derSequence([
    derOid([0x55, 0x1d, 0x11]),
    derOctetString(derSequence(altNames)),
  ]);

  const extensions = derExplicit(3, derSequence([
    basicConstraints,
    keyUsage,
    extKeyUsage,
    subjectAltName,
  ]));

  const tbs = derSequence([
    derExplicit(0, derInteger(new Uint8Array([2]))),
    derInteger(randomSerial()),
    algId,
    subject,
    derSequence([utcTime(notBefore), utcTime(notAfter)]),
    subject,
    spki,
    extensions,
  ]);

  const signer = cryptoFramework.createSign('RSA|PKCS1|SHA256');
  signer.initSync(keyPair.priKey);
  signer.updateSync({ data: tbs });
  const signature = signer.signSync(null).data;

  const certificate = derSequence([
    tbs,
    sha256WithRsa,
    derBitString(signature, 0),
  ]);

  return {
    certificatePem: pemWrap('CERTIFICATE', certificate),
    privateKeyPem,
  };
}
