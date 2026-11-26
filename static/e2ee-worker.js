"use strict";

self.addEventListener("rtctransform", (event) => {
  const transformer = event.transformer;
  const decrypting = transformer.options.mode === "decrypt";
  const rawKey = new Uint8Array(transformer.options.rawKey);
  const keyPromise = crypto.subtle.importKey("raw", rawKey, "AES-GCM", false, [
    decrypting ? "decrypt" : "encrypt",
  ]);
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

function headerSize(frame) {
  if (frame.type === "key") return 10;
  if (frame.type === "delta") return 3;
  return 1;
}

async function encryptFrame(key, frame) {
  const data = new Uint8Array(frame.data);
  const offset = Math.min(headerSize(frame), data.length);
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const header = data.slice(0, offset);
  const cipher = new Uint8Array(
    await crypto.subtle.encrypt({ name: "AES-GCM", iv, additionalData: header }, key, data.slice(offset))
  );
  const packed = new Uint8Array(offset + iv.length + cipher.length + 1);
  packed.set(data.subarray(0, offset), 0);
  packed.set(iv, offset);
  packed.set(cipher, offset + iv.length);
  packed[packed.length - 1] = offset;
  return packed.buffer;
}

async function decryptFrame(key, frame) {
  const data = new Uint8Array(frame.data);
  if (data.length < 1 + 12 + 16) throw new Error("short");
  const offset = data[data.length - 1];
  if (offset > 32 || data.length < offset + 12 + 16 + 1) throw new Error("bad");
  const iv = data.slice(offset, offset + 12);
  const cipher = data.slice(offset + 12, data.length - 1);
  const header = data.slice(0, offset);
  const plain = new Uint8Array(
    await crypto.subtle.decrypt({ name: "AES-GCM", iv, additionalData: header }, key, cipher)
  );
  const out = new Uint8Array(offset + plain.length);
  out.set(data.subarray(0, offset), 0);
  out.set(plain, offset);
  return out.buffer;
}
