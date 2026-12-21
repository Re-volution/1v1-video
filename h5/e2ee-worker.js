"use strict";

const IV_LENGTH = 12;
const TAG_LENGTH = 16;
const KEY_INDEX = 0;
const FRAME_SALT = new TextEncoder().encode("1v1-video-frame-v1");

self.addEventListener("rtctransform", (event) => {
  const transformer = event.transformer;
  const decrypting = transformer.options.mode === "decrypt";
  const rawKey = new Uint8Array(transformer.options.rawKey);
  const keyPromise = deriveFrameKey(rawKey, decrypting ? "decrypt" : "encrypt");
  const stream = new TransformStream({
    async transform(frame, controller) {
      if (!frame.data || frame.data.byteLength === 0) {
        controller.enqueue(frame);
        return;
      }
      try {
        const key = await keyPromise;
        frame.data = decrypting ? await decryptFrame(key, frame) : await encryptFrame(key, frame);
        controller.enqueue(frame);
      } catch (err) {
        /* 私钥不对或帧损坏时丢掉，避免送进解码器 */
      }
    },
  });
  transformer.readable.pipeThrough(stream).pipeTo(transformer.writable).catch(() => {});
});

async function deriveFrameKey(rawKey, usage) {
  const material = await crypto.subtle.importKey("raw", rawKey, "PBKDF2", false, ["deriveBits"]);
  const bits = await crypto.subtle.deriveBits(
    { name: "PBKDF2", salt: FRAME_SALT, iterations: 100000, hash: "SHA-256" },
    material,
    128
  );
  return crypto.subtle.importKey("raw", bits, "AES-GCM", false, [usage]);
}

function frameCodec(frame) {
  if (typeof frame.type !== "string") return "audio";
  const mime = String((frame.getMetadata && frame.getMetadata().mimeType) || "").toLowerCase();
  if (mime.includes("h264")) return "h264";
  if (mime.includes("h265") || mime.includes("hevc")) return "h265";
  if (mime.includes("vp8")) return "vp8";
  if (mime.includes("vp9")) return "vp9";
  if (mime.includes("av1")) return "av1";
  const data = new Uint8Array(frame.data);
  if (firstH264Slice(data)) return "h264";
  return "vp8";
}

function unencryptedBytes(frame, data) {
  const codec = frameCodec(frame);
  let count = 0;
  if (codec === "audio") count = 1;
  else if (codec === "vp8") count = frame.type === "key" ? 10 : 3;
  else if (codec === "h264") {
    const slice = firstH264Slice(data);
    count = slice ? slice.payloadStart + 2 : 0;
  } else if (codec === "h265") {
    const slice = firstH265Slice(data);
    count = slice ? slice.payloadStart + 2 : 0;
  }
  return count & 0xff;
}

function findNaluIndices(data) {
  const sequences = [];
  if (data.length < 3) return sequences;
  const end = data.length - 3;
  for (let i = 0; i < end; ) {
    if (data[i + 2] > 1) {
      i += 3;
    } else if (data[i + 2] === 1) {
      if (data[i + 1] === 0 && data[i] === 0) {
        const index = { start: i, payloadStart: i + 3, payloadSize: 0 };
        if (index.start > 0 && data[index.start - 1] === 0) index.start -= 1;
        if (sequences.length) {
          const prev = sequences[sequences.length - 1];
          prev.payloadSize = index.start - prev.payloadStart;
        }
        sequences.push(index);
      }
      i += 3;
    } else {
      i += 1;
    }
  }
  if (sequences.length) {
    const last = sequences[sequences.length - 1];
    last.payloadSize = data.length - last.payloadStart;
  }
  return sequences;
}

function firstH264Slice(data) {
  for (const index of findNaluIndices(data)) {
    if (index.payloadStart >= data.length) continue;
    const naluType = data[index.payloadStart] & 0x1f;
    if (naluType === 5 || naluType === 1) return index;
  }
  return null;
}

function firstH265Slice(data) {
  for (const index of findNaluIndices(data)) {
    if (index.payloadStart >= data.length) continue;
    const naluType = (data[index.payloadStart] >> 1) & 0x3f;
    if (isH265Slice(naluType)) return index;
  }
  return null;
}

function isH265Slice(naluType) {
  return (
    naluType === 0 ||
    naluType === 1 ||
    naluType === 2 ||
    naluType === 3 ||
    naluType === 4 ||
    naluType === 5 ||
    naluType === 6 ||
    naluType === 7 ||
    naluType === 8 ||
    naluType === 9 ||
    naluType === 16 ||
    naluType === 17 ||
    naluType === 18 ||
    naluType === 19 ||
    naluType === 20 ||
    naluType === 21
  );
}

function needsRbspUnescaping(data) {
  for (let i = 0; i + 3 < data.length; i++) {
    if (data[i] === 0 && data[i + 1] === 0 && data[i + 2] === 3) return true;
  }
  return false;
}

function parseRbsp(data) {
  const out = [];
  for (let i = 0; i < data.length; ) {
    if (data.length - i >= 3 && data[i] === 0 && data[i + 1] === 0 && data[i + 2] === 3) {
      out.push(0, 0);
      i += 3;
    } else {
      out.push(data[i++]);
    }
  }
  return Uint8Array.from(out);
}

function writeRbsp(bytes) {
  const out = [];
  let zeros = 0;
  for (const byte of bytes) {
    if (byte <= 3 && zeros >= 2) {
      out.push(3);
      zeros = 0;
    }
    out.push(byte);
    zeros = byte === 0 ? zeros + 1 : 0;
  }
  return Uint8Array.from(out);
}

function readExpGolomb(state) {
  let zeros = 0;
  while (true) {
    if (state.bit >= state.bits.length) {
      state.ok = false;
      return 0;
    }
    const bit = state.bits[state.bit++];
    if (bit === 1) break;
    zeros += 1;
    if (zeros > 31) {
      state.ok = false;
      return 0;
    }
  }
  let value = 0;
  for (let i = 0; i < zeros; i++) {
    if (state.bit >= state.bits.length) {
      state.ok = false;
      return 0;
    }
    value = (value << 1) | state.bits[state.bit++];
  }
  return (1 << zeros) - 1 + value;
}

function parseH264IdrPpsId(nalu) {
  if (nalu.length < 2 || (nalu[0] & 0x1f) !== 5) return null;
  const slice = nalu.subarray(1, 1 + Math.min(16, nalu.length - 1));
  const rbsp = parseRbsp(slice);
  const bits = [];
  for (const byte of rbsp) {
    for (let shift = 7; shift >= 0; shift--) bits.push((byte >> shift) & 1);
  }
  const state = { bits, bit: 0, ok: true };
  readExpGolomb(state);
  readExpGolomb(state);
  const ppsId = readExpGolomb(state);
  return state.ok ? ppsId : null;
}

function concatBytes(parts) {
  let size = 0;
  for (const part of parts) size += part.length;
  const out = new Uint8Array(size);
  let offset = 0;
  for (const part of parts) {
    out.set(part, offset);
    offset += part.length;
  }
  return out;
}

async function encryptFrame(key, frame) {
  const data = new Uint8Array(frame.data);
  const headerLength = unencryptedBytes(frame, data);
  if (headerLength > data.length) throw new Error("short");
  const header = data.subarray(0, headerLength);
  const payload = data.subarray(headerLength);
  const codec = frameCodec(frame);
  const ppsId =
    codec === "h264" && headerLength >= 2 ? parseH264IdrPpsId(data.subarray(headerLength - 2)) : null;

  let cipher = null;
  let iv = null;
  for (let attempt = 1; ; attempt++) {
    iv = crypto.getRandomValues(new Uint8Array(IV_LENGTH));
    cipher = new Uint8Array(
      await crypto.subtle.encrypt({ name: "AES-GCM", iv, additionalData: header }, key, payload)
    );
    if (ppsId === null || attempt === 16) break;
    const sentSlice = concatBytes([data.subarray(headerLength - 2, headerLength), writeRbsp(cipher.subarray(0, 16))]);
    if (parseH264IdrPpsId(sentSlice) === ppsId) break;
  }

  const trailer = Uint8Array.of(IV_LENGTH, KEY_INDEX);
  const tail = concatBytes([cipher, iv, trailer]);
  const escaped = codec === "h264" || codec === "h265" ? writeRbsp(tail) : tail;
  return concatBytes([header, escaped]).buffer;
}

async function decryptFrame(key, frame) {
  let data = new Uint8Array(frame.data);
  const headerLength = unencryptedBytes(frame, data);
  if (data.length < headerLength + IV_LENGTH + 2 + TAG_LENGTH) throw new Error("short");
  const header = data.subarray(0, headerLength);
  let tail = data.subarray(headerLength);
  const codec = frameCodec(frame);
  if ((codec === "h264" || codec === "h265") && needsRbspUnescaping(tail)) {
    tail = parseRbsp(tail);
    data = concatBytes([header, tail]);
    tail = data.subarray(headerLength);
  }
  if (tail.length < IV_LENGTH + 2 + TAG_LENGTH) throw new Error("short");
  const ivLength = tail[tail.length - 2];
  const keyIndex = tail[tail.length - 1];
  if (ivLength !== IV_LENGTH || keyIndex !== KEY_INDEX) throw new Error("bad");
  const iv = tail.subarray(tail.length - 2 - ivLength, tail.length - 2);
  const cipher = tail.subarray(0, tail.length - ivLength - 2);
  const plain = new Uint8Array(
    await crypto.subtle.decrypt({ name: "AES-GCM", iv, additionalData: header }, key, cipher)
  );
  return concatBytes([header, plain]).buffer;
}
