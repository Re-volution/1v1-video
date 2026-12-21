"use strict";

const RESOLUTIONS = {
  "1080": { width: 1920, height: 1080, bitrate: 2500000, fps: 30 },
  "720": { width: 1280, height: 720, bitrate: 1200000, fps: 30 },
  "480": { width: 854, height: 480, bitrate: 600000, fps: 24 },
  "360": { width: 640, height: 360, bitrate: 350000, fps: 24 },
  "240": { width: 426, height: 240, bitrate: 180000, fps: 15 },
};

const RTC_CONFIG = {
  iceServers: [
    { urls: "stun:stun.l.google.com:19302" },
    { urls: "stun:stun.cloudflare.com:3478" },
  ],
};

const lobby = document.querySelector("#lobby");
const callScreen = document.querySelector("#call");
const joinForm = document.querySelector("#join-form");
const roomInput = document.querySelector("#room");
const secretInput = document.querySelector("#secret");
const nameInput = document.querySelector("#name");
const relayInput = document.querySelector("#relay");
const resolutionInput = document.querySelector("#resolution");
const resolutionLive = document.querySelector("#resolution-live");
const joinBtn = document.querySelector("#join");
const randomBtn = document.querySelector("#random");
const sharePreview = document.querySelector("#share-preview");
const insecure = document.querySelector("#insecure");
const remoteVideo = document.querySelector("#remote");
const localVideo = document.querySelector("#local");
const localWrap = document.querySelector("#local-wrap");
const waiting = document.querySelector("#waiting");
const waitTitle = document.querySelector("#wait-title");
const waitDesc = document.querySelector("#wait-desc");
const invite = document.querySelector("#invite");
const retryBtn = document.querySelector("#retry");
const soundPrompt = document.querySelector("#sound-prompt");
const statusDot = document.querySelector("#status-dot");
const statusText = document.querySelector("#status-text");
const duration = document.querySelector("#duration");
const roomLabel = document.querySelector("#room-label");
const copyBtn = document.querySelector("#btn-copy");
const micBtn = document.querySelector("#btn-mic");
const camBtn = document.querySelector("#btn-cam");
const hangupBtn = document.querySelector("#btn-hangup");
const flipBtn = document.querySelector("#flip");
const cameraPicker = document.querySelector("#camera-picker");
const cameraSelect = document.querySelector("#camera-select");
const micPicker = document.querySelector("#mic-picker");
const micSelect = document.querySelector("#mic-select");
const toastEl = document.querySelector("#toast");

let ws = null;
let pc = null;
let localStream = null;
let pendingCandidates = [];
let roomId = "";
let facing = "user";
let cameras = [];
let currentDeviceId = "";
let switchingCamera = false;
let mics = [];
let currentMicId = "";
let switchingMic = false;
let active = false;
let joining = false;
let kicked = false;
let timerId = 0;
let pingTimer = 0;
const inbox = [];
let pumping = false;
let toastTimer = 0;
let playGeneration = 0;
let mediaKey = null;
let rawKey = null;
let e2eeWorker = null;
let pendingHello = "";
let keyTimer = 0;
let keyReady = false;
let forceRelay = false;
let relayIceServers = null;

const textEncoder = new TextEncoder();
const textDecoder = new TextDecoder();

localVideo.playsInline = true;
remoteVideo.playsInline = true;
localVideo.muted = true;

function toast(text) {
  toastEl.textContent = text;
  toastEl.classList.add("show");
  window.clearTimeout(toastTimer);
  toastTimer = window.setTimeout(() => toastEl.classList.remove("show"), 2600);
}

function setStatus(text, mode) {
  statusText.textContent = text;
  statusDot.dataset.mode = mode;
}

function showWaiting(title, desc) {
  callScreen.classList.remove("clean");
  waitTitle.textContent = title;
  waitDesc.textContent = desc;
  waiting.classList.remove("hidden");
  playGeneration += 1;
  soundPrompt.classList.add("hidden");
}

function showLive() {
  waiting.classList.add("hidden");
  retryBtn.classList.add("hidden");
  soundPrompt.classList.add("hidden");
  startTimer();
  const generation = ++playGeneration;
  const play = remoteVideo.play();
  if (play) {
    play.catch(() => {
      if (generation !== playGeneration) return;
      soundPrompt.classList.remove("hidden");
    });
  }
}

function startTimer() {
  if (timerId) return;
  const startedAt = Date.now();
  duration.classList.remove("hidden");
  const tick = () => {
    const total = Math.floor((Date.now() - startedAt) / 1000);
    const mm = String(Math.floor(total / 60)).padStart(2, "0");
    const ss = String(total % 60).padStart(2, "0");
    duration.textContent = `${mm}:${ss}`;
  };
  tick();
  timerId = window.setInterval(tick, 1000);
}

function stopTimer() {
  window.clearInterval(timerId);
  timerId = 0;
  duration.textContent = "00:00";
  duration.classList.add("hidden");
}

function supportsE2EE() {
  return !!(window.isSecureContext && crypto.subtle && typeof RTCRtpScriptTransform === "function");
}

async function deriveKey(secret, room) {
  const material = await crypto.subtle.importKey("raw", textEncoder.encode(secret), "PBKDF2", false, ["deriveKey"]);
  const salt = textEncoder.encode(`1v1-video-e2ee-v1|${room}`);
  return crypto.subtle.deriveKey(
    { name: "PBKDF2", salt, iterations: 100000, hash: "SHA-256" },
    material,
    { name: "AES-GCM", length: 256 },
    true,
    ["encrypt", "decrypt"]
  );
}

function bytesToB64(bytes) {
  let binary = "";
  const chunk = 0x8000;
  for (let i = 0; i < bytes.length; i += chunk) {
    binary += String.fromCharCode(...bytes.subarray(i, i + chunk));
  }
  return btoa(binary);
}

function b64ToBytes(value) {
  const binary = atob(value);
  const bytes = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i += 1) bytes[i] = binary.charCodeAt(i);
  return bytes;
}

async function encryptJson(key, value) {
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const cipher = new Uint8Array(
    await crypto.subtle.encrypt({ name: "AES-GCM", iv }, key, textEncoder.encode(JSON.stringify(value)))
  );
  const packed = new Uint8Array(iv.length + cipher.length);
  packed.set(iv, 0);
  packed.set(cipher, iv.length);
  return bytesToB64(packed);
}

async function decryptJson(key, payload) {
  const packed = b64ToBytes(payload);
  if (packed.length < 12 + 16) throw new Error("short");
  const plain = await crypto.subtle.decrypt(
    { name: "AES-GCM", iv: packed.slice(0, 12) },
    key,
    packed.slice(12)
  );
  return JSON.parse(textDecoder.decode(plain));
}

function wipeKey() {
  window.clearTimeout(keyTimer);
  keyTimer = 0;
  keyReady = false;
  pendingHello = "";
  mediaKey = null;
  if (rawKey) rawKey.fill(0);
  rawKey = null;
  if (e2eeWorker) {
    e2eeWorker.terminate();
    e2eeWorker = null;
  }
}

function armKeyTimer() {
  window.clearTimeout(keyTimer);
  keyTimer = window.setTimeout(() => {
    if (!active || keyReady) return;
    toast("私钥没有对上，或对方没有响应");
    exitToLobby();
  }, 8000);
}

async function sendSecret(inner) {
  if (!mediaKey) return;
  send({ type: "cipher", payload: await encryptJson(mediaKey, inner) });
}

function rejectKey() {
  send({ type: "key-mismatch" });
  toast("两边的私钥不一致");
  exitToLobby();
}

function attachE2EE(current) {
  if (!supportsE2EE() || !rawKey) {
    throw Object.assign(new Error("no-e2ee"), { code: "no-e2ee" });
  }
  if (!e2eeWorker) e2eeWorker = new Worker("/static/e2ee-worker.js?v=7");
  for (const transceiver of current.getTransceivers()) {
    if (!transceiver.sender.transform) {
      const encryptKey = rawKey.slice();
      transceiver.sender.transform = new RTCRtpScriptTransform(e2eeWorker, { rawKey: encryptKey, mode: "encrypt" });
    }
    if (!transceiver.receiver.transform) {
      const decryptKey = rawKey.slice();
      transceiver.receiver.transform = new RTCRtpScriptTransform(e2eeWorker, { rawKey: decryptKey, mode: "decrypt" });
    }
  }
}

function normalizeRoom(raw) {
  const text = raw.trim();
  if (/^https?:\/\//i.test(text)) {
    try {
      const room = new URL(text).searchParams.get("room");
      if (room) return room.trim().toLowerCase().replace(/\s+/g, "");
    } catch (err) {
      /* 按普通房间号处理 */
    }
  }
  return text.toLowerCase().replace(/\s+/g, "");
}

function updateSharePreview() {
  const raw = roomInput.value.trim();
  if (!raw) {
    sharePreview.textContent = "把链接发给对方，打开就是同一个房间";
    return;
  }
  const room = normalizeRoom(raw);
  if (/^[a-z0-9]{3,12}$/.test(room)) {
    sharePreview.textContent = `${location.origin}/?room=${room}`;
    return;
  }
  sharePreview.textContent = "房间号为 3–12 位字母或数字";
}

function isPhoneBrowser() {
  return /Android|iPhone|iPad|iPod/i.test(navigator.userAgent);
}

function mediaErrorText(err) {
  if (/MicroMessenger/i.test(navigator.userAgent)) {
    return "微信里打不开摄像头，请用右上角菜单在 Safari 或 Chrome 中打开";
  }
  const name = err && err.name;
  if (!navigator.mediaDevices || !window.isSecureContext || name === "SecurityError") {
    return isPhoneBrowser()
      ? "手机浏览器需要 HTTPS 才能打开摄像头。请用 https 地址打开，并选择继续访问。"
      : "请用 localhost 或 HTTPS 打开，浏览器才允许使用摄像头。";
  }
  if (name === "NotAllowedError" || name === "PermissionDeniedError") {
    return isPhoneBrowser()
      ? "请允许使用摄像头和麦克风。若没有弹出授权，检查系统设置里浏览器的相机权限。"
      : "请允许使用摄像头和麦克风";
  }
  if (name === "NotReadableError" || name === "TrackStartError" || name === "AbortError") {
    return "摄像头正被其他程序占用。请关掉占用它的软件，或换一个没被占用的摄像头";
  }
  if (name === "NotFoundError" || name === "DevicesNotFoundError" || name === "OverconstrainedError") {
    return "没有找到可用的摄像头或麦克风";
  }
  return "无法打开摄像头或麦克风";
}

function isHardMediaError(err) {
  const name = err && err.name;
  return name === "NotAllowedError" || name === "PermissionDeniedError" || name === "SecurityError";
}

function looksVirtualCamera(label) {
  return /virtual|obs|manycam|snap camera|mmhmm|droidcam|iriun|vcam|nvidia broadcast|虚拟/i.test(label || "");
}

function chosenSize() {
  const key = (resolutionInput && resolutionInput.value) || "720";
  return RESOLUTIONS[key] || RESOLUTIONS["720"];
}

function rememberSize(value) {
  const key = RESOLUTIONS[value] ? value : "720";
  if (resolutionInput) resolutionInput.value = key;
  if (resolutionLive) resolutionLive.value = key;
  localStorage.setItem("vc-size", key);
}

function videoConstraints(deviceId) {
  const size = chosenSize();
  const video = {
    width: { ideal: size.width },
    height: { ideal: size.height },
    frameRate: { ideal: size.fps },
  };
  if (deviceId) video.deviceId = { exact: deviceId };
  return video;
}

async function applyUploadLimit(attempt) {
  const size = chosenSize();
  const track = localStream && localStream.getVideoTracks()[0];
  if (track && track.applyConstraints) {
    const settings = track.getSettings ? track.getSettings() : {};
    const height = settings.height || 0;
    const fps = settings.frameRate || 0;
    const needsResize = !height || Math.abs(height - size.height) > size.height * 0.15 || (fps && Math.abs(fps - size.fps) > 2);
    if (needsResize) {
      try {
        await track.applyConstraints({
          width: { ideal: size.width },
          height: { ideal: size.height },
          frameRate: { ideal: size.fps },
        });
      } catch (err) {
        /* 摄像头不接受这个尺寸时，仍靠编码码率压低上传 */
      }
    }
  }
  if (!pc || !pc.getSenders) return;
  const sender = pc.getSenders().find((item) => item.track && item.track.kind === "video");
  if (!sender || !sender.getParameters || !sender.setParameters) return;
  const params = sender.getParameters();
  if (!params.encodings || !params.encodings.length) {
    if ((attempt || 0) < 8) window.setTimeout(() => void applyUploadLimit((attempt || 0) + 1), 300);
    return;
  }
  params.encodings[0].maxBitrate = size.bitrate;
  params.encodings[0].maxFramerate = size.fps;
  delete params.encodings[0].scaleResolutionDownBy;
  try {
    await sender.setParameters(params);
  } catch (err) {
    /* 个别浏览器不接受中途改码率 */
  }
}

async function openVideo(deviceId) {
  const attempts = deviceId ? [videoConstraints(deviceId), { deviceId: { exact: deviceId } }] : [videoConstraints(""), true];
  let lastError = null;
  for (const video of attempts) {
    try {
      return await navigator.mediaDevices.getUserMedia({ audio: false, video });
    } catch (err) {
      lastError = err;
      if (isHardMediaError(err)) throw err;
    }
  }
  throw lastError || new Error("media");
}

function audioConstraints(deviceId) {
  const audio = { echoCancellation: true, noiseSuppression: true };
  if (deviceId) audio.deviceId = { exact: deviceId };
  return audio;
}

function savedMicId() {
  try {
    return localStorage.getItem("vc-mic") || "";
  } catch (err) {
    return "";
  }
}

function rememberMic(deviceId) {
  currentMicId = deviceId || "";
  try {
    if (currentMicId) localStorage.setItem("vc-mic", currentMicId);
    else localStorage.removeItem("vc-mic");
  } catch (err) {
    /* 浏览器禁止保存时，这次通话里仍然用选中的麦克风 */
  }
}

async function openAudio(deviceId) {
  const attempts = deviceId ? [audioConstraints(deviceId), audioConstraints("")] : [audioConstraints("")];
  let lastError = null;
  for (const audio of attempts) {
    try {
      return await navigator.mediaDevices.getUserMedia({ audio, video: false });
    } catch (err) {
      lastError = err;
      if (isHardMediaError(err)) throw err;
    }
  }
  throw lastError || new Error("media");
}

function stopMedia() {
  cameras = [];
  currentDeviceId = "";
  mics = [];
  currentMicId = "";
  if (cameraSelect) cameraSelect.replaceChildren();
  if (cameraPicker) cameraPicker.classList.add("hidden");
  if (micSelect) micSelect.replaceChildren();
  if (micPicker) micPicker.classList.add("hidden");
  if (flipBtn) flipBtn.classList.remove("hidden");
  if (!localStream) return;
  for (const track of localStream.getTracks()) track.stop();
  localStream = null;
  localVideo.srcObject = null;
}

async function startMedia() {
  stopMedia();
  if (!navigator.mediaDevices || !navigator.mediaDevices.getUserMedia) {
    throw Object.assign(new Error("media"), { name: "NotSupportedError" });
  }

  let audioStream = null;
  let videoStream = null;
  let lastError = null;
  let defaultCameraFailed = false;

  const preferredMic = savedMicId();
  try {
    const both = await navigator.mediaDevices.getUserMedia({
      audio: audioConstraints(preferredMic),
      video: videoConstraints(""),
    });
    audioStream = new MediaStream(both.getAudioTracks());
    const videoTracks = both.getVideoTracks();
    videoStream = videoTracks.length ? new MediaStream(videoTracks) : null;
  } catch (err) {
    lastError = err;
    if (isHardMediaError(err)) throw err;
    defaultCameraFailed = !preferredMic;
  }

  if (!audioStream) {
    try {
      audioStream = await openAudio(preferredMic);
    } catch (err) {
      lastError = err;
      if (isHardMediaError(err)) throw err;
    }
  }

  if (!videoStream) {
    let devices = [];
    try {
      devices = await navigator.mediaDevices.enumerateDevices();
    } catch (err) {
      devices = [];
    }
    const videos = devices
      .filter((device) => device.kind === "videoinput" && device.deviceId)
      .sort((a, b) => Number(looksVirtualCamera(b.label)) - Number(looksVirtualCamera(a.label)));
    for (const device of videos) {
      try {
        videoStream = await openVideo(device.deviceId);
        break;
      } catch (err) {
        lastError = err;
        if (isHardMediaError(err)) throw err;
      }
    }
  }

  const tracks = [
    ...(audioStream ? audioStream.getAudioTracks() : []),
    ...(videoStream ? videoStream.getVideoTracks() : []),
  ];
  if (!tracks.length) throw lastError || new Error("media");

  localStream = new MediaStream(tracks);
  localVideo.srcObject = localStream;
  await localVideo.play().catch(() => {});
  const track = localStream.getVideoTracks()[0];
  const hasVideo = !!track;
  currentDeviceId = track && track.getSettings ? track.getSettings().deviceId || "" : "";
  const micTrack = localStream.getAudioTracks()[0];
  if (micTrack) rememberMic((micTrack.getSettings && micTrack.getSettings().deviceId) || preferredMic);
  const front = hasVideo && looksLikeFrontCamera(track.label);
  facing = front ? "user" : "environment";
  localVideo.classList.toggle("mirror", front);
  localWrap.classList.toggle("no-video", !hasVideo);
  localWrap.classList.remove("cam-off");
  if (!hasVideo) {
    toast(defaultCameraFailed ? "摄像头正被其他程序占用，已改为语音通话" : "没有摄像头，已改为语音通话");
  } else if (defaultCameraFailed) {
    toast(`默认摄像头打不开，已改用「${track.label || "另一个摄像头"}」`);
  }
  await refreshCameras();
}

function cameraLabel(device, index) {
  return device.label || `摄像头 ${index + 1}`;
}

function looksLikeFrontCamera(label) {
  return /front|user|前置|facetime|selfie|内置/i.test(label || "");
}

async function refreshCameras() {
  if (!navigator.mediaDevices || !navigator.mediaDevices.enumerateDevices) return;
  const devices = await navigator.mediaDevices.enumerateDevices();
  cameras = devices.filter((device) => device.kind === "videoinput");
  const previous = cameraSelect.value;
  cameraSelect.replaceChildren();
  cameras.forEach((device, index) => {
    const option = document.createElement("option");
    option.value = device.deviceId;
    option.textContent = cameraLabel(device, index);
    cameraSelect.append(option);
  });
  const selected = cameras.some((device) => device.deviceId === currentDeviceId) ? currentDeviceId : previous;
  if (selected) cameraSelect.value = selected;
  const hasVideo = !!(localStream && localStream.getVideoTracks().length);
  cameraPicker.classList.toggle("hidden", cameras.length === 0 || (hasVideo && cameras.length < 2));
  flipBtn.classList.toggle("hidden", cameras.length < 2);
  await refreshMics();
}

async function refreshMics() {
  if (!navigator.mediaDevices || !navigator.mediaDevices.enumerateDevices || !micSelect) return;
  const devices = await navigator.mediaDevices.enumerateDevices();
  mics = devices.filter((device) => device.kind === "audioinput");
  if (!currentMicId && localStream) {
    const track = localStream.getAudioTracks()[0];
    currentMicId = track && track.getSettings ? track.getSettings().deviceId || "" : "";
  }
  const previous = micSelect.value;
  micSelect.replaceChildren();
  mics.forEach((device, index) => {
    const option = document.createElement("option");
    option.value = device.deviceId;
    option.textContent = device.label || `麦克风 ${index + 1}`;
    micSelect.append(option);
  });
  const selected = mics.some((device) => device.deviceId === currentMicId) ? currentMicId : previous;
  if (selected && mics.some((device) => device.deviceId === selected)) micSelect.value = selected;
  micPicker.classList.toggle("hidden", mics.length < 2);
}

async function useMic(deviceId) {
  if (!deviceId || switchingMic || !localStream) return false;
  const current = localStream.getAudioTracks()[0];
  if (current && current.getSettings && current.getSettings().deviceId === deviceId) return true;
  switchingMic = true;
  micSelect.disabled = true;
  try {
    const extra = await openAudio(deviceId);
    const newTrack = extra.getAudioTracks()[0];
    if (!newTrack) throw new Error("media");
    const wasEnabled = current ? current.enabled : !micBtn.classList.contains("off");
    newTrack.enabled = wasEnabled;
    if (current) {
      localStream.removeTrack(current);
      current.stop();
    }
    localStream.addTrack(newTrack);
    extra.getTracks().forEach((track) => {
      if (track !== newTrack) track.stop();
    });
    const actualId = (newTrack.getSettings && newTrack.getSettings().deviceId) || deviceId;
    rememberMic(actualId);
    const sender = pc && pc.getSenders().find((item) => item.track && item.track.kind === "audio");
    if (sender) {
      await sender.replaceTrack(newTrack);
    } else if (pc) {
      pc.addTrack(newTrack, localStream);
      if (pc.localDescription && pc.signalingState === "stable") {
        attachE2EE(pc);
        const offer = await pc.createOffer();
        await pc.setLocalDescription(offer);
        await sendSecret({ type: "offer", sdp: { type: pc.localDescription.type, sdp: pc.localDescription.sdp } });
      }
    }
    const chosen = mics.find((device) => device.deviceId === actualId);
    toast(`已改用「${(chosen && chosen.label) || newTrack.label || "麦克风"}」`);
    await refreshMics();
    return true;
  } catch (err) {
    if (currentMicId) micSelect.value = currentMicId;
    const busy = err && (err.name === "NotReadableError" || err.name === "TrackStartError");
    toast(busy ? "这个麦克风正被其他程序占用" : "无法切换到这个麦克风");
    return false;
  } finally {
    switchingMic = false;
    if (micSelect) micSelect.disabled = false;
  }
}

async function useCamera(deviceId) {
  if (!deviceId || switchingCamera || !localStream) return false;
  const current = localStream.getVideoTracks()[0];
  if (current && current.getSettings && current.getSettings().deviceId === deviceId) return true;
  switchingCamera = true;
  cameraSelect.disabled = true;
  try {
    const extra = await openVideo(deviceId);
    const newTrack = extra.getVideoTracks()[0];
    const wasEnabled = current ? current.enabled : true;
    newTrack.enabled = wasEnabled;
    if (current) {
      localStream.removeTrack(current);
      current.stop();
    }
    localStream.addTrack(newTrack);
    localVideo.srcObject = localStream;
    currentDeviceId = (newTrack.getSettings && newTrack.getSettings().deviceId) || deviceId;
    const chosen = cameras.find((device) => device.deviceId === currentDeviceId);
    const front = looksLikeFrontCamera((chosen && chosen.label) || newTrack.label);
    facing = front ? "user" : "environment";
    localVideo.classList.toggle("mirror", front);
    const sender = pc && pc.getSenders().find((item) => item.track && item.track.kind === "video");
    if (sender) {
      await sender.replaceTrack(newTrack);
    } else if (pc) {
      pc.addTrack(newTrack, localStream);
      if (pc.localDescription && pc.signalingState === "stable") {
        attachE2EE(pc);
        const offer = await pc.createOffer();
        await pc.setLocalDescription(offer);
        await sendSecret({ type: "offer", sdp: { type: pc.localDescription.type, sdp: pc.localDescription.sdp } });
      }
    }
    localWrap.classList.toggle("cam-off", !wasEnabled);
    localWrap.classList.remove("no-video");
    await applyUploadLimit();
    await refreshCameras();
    return true;
  } catch (err) {
    if (currentDeviceId) cameraSelect.value = currentDeviceId;
    const busy = err && (err.name === "NotReadableError" || err.name === "TrackStartError");
    toast(busy ? "这个摄像头正被其他程序占用" : "无法切换到这个摄像头");
    return false;
  } finally {
    switchingCamera = false;
    cameraSelect.disabled = false;
  }
}

function closePc() {
  pendingCandidates = [];
  const current = pc;
  pc = null;
  if (!current) return;
  current.ontrack = null;
  current.onicecandidate = null;
  current.oniceconnectionstatechange = null;
  current.close();
  remoteVideo.srcObject = null;
}

function peerConfig() {
  if (forceRelay && relayIceServers) {
    return { iceServers: relayIceServers, iceTransportPolicy: "relay" };
  }
  return RTC_CONFIG;
}

function setupPc() {
  closePc();
  const current = new RTCPeerConnection(peerConfig());
  pc = current;
  for (const track of localStream.getTracks()) current.addTrack(track, localStream);
  attachE2EE(current);
  void applyUploadLimit();
  current.onicecandidate = (event) => {
    if (event.candidate) void sendSecret({ type: "ice", candidate: event.candidate.toJSON() });
  };
  current.ontrack = (event) => {
    if (pc !== current) return;
    const [stream] = event.streams;
    if (stream) {
      remoteVideo.srcObject = stream;
    } else {
      const inbound = remoteVideo.srcObject instanceof MediaStream ? remoteVideo.srcObject : new MediaStream();
      inbound.addTrack(event.track);
      remoteVideo.srcObject = inbound;
    }
    showLive();
    setStatus(peerStatus(), "live");
  };
  current.oniceconnectionstatechange = () => {
    if (pc !== current) return;
    const state = current.iceConnectionState;
    if (state === "connected" || state === "completed") {
      setStatus(peerStatus(), "live");
      showLive();
      void applyUploadLimit();
    } else if (state === "checking" || state === "new") {
      setStatus(forceRelay ? "正在经中心服接通" : "正在接通", "wait");
    } else if (state === "disconnected") {
      setStatus(forceRelay ? "中心服转发不稳定" : "网络不稳定", "bad");
    } else if (state === "failed") {
      setStatus("连接失败", "bad");
      showWaiting(
        "连接失败",
        forceRelay
          ? "服务器转发没有成功。请刷新后再进入一次。"
          : "两边无法直连。返回后勾选「强制走中心服」，再进入房间。"
      );
      retryBtn.classList.remove("hidden");
    }
  };
}

let peerName = "";

function peerStatus() {
  return peerName ? `已接通 · ${peerName}` : "已接通";
}

async function flushIce() {
  const queued = pendingCandidates;
  pendingCandidates = [];
  for (const candidate of queued) {
    try {
      await pc.addIceCandidate(candidate);
    } catch (err) {
      console.warn(err);
    }
  }
}

function send(payload) {
  if (ws && ws.readyState === WebSocket.OPEN) ws.send(JSON.stringify(payload));
}

function destroySocket() {
  window.clearInterval(pingTimer);
  pingTimer = 0;
  if (!ws) return;
  const socket = ws;
  ws = null;
  socket.onopen = null;
  socket.onmessage = null;
  socket.onerror = null;
  socket.onclose = null;
  try {
    socket.close();
  } catch (err) {
    /* 已经关上 */
  }
}

function connect(room, name) {
  destroySocket();
  const protocol = location.protocol === "https:" ? "wss" : "ws";
  const socket = new WebSocket(`${protocol}://${location.host}/ws`);
  ws = socket;
  socket.onopen = () => {
    if (ws !== socket) return;
    send({ type: "join", room, name, relay: !!(relayInput && relayInput.checked) });
    pingTimer = window.setInterval(() => send({ type: "ping" }), 15000);
  };
  socket.onmessage = (event) => {
    if (ws !== socket) return;
    try {
      inbox.push(JSON.parse(event.data));
    } catch (err) {
      return;
    }
    void pump();
  };
  socket.onerror = () => {
    if (ws !== socket) return;
    toast("信令连接失败");
  };
  socket.onclose = () => {
    if (ws !== socket) return;
    if (!active || kicked) return;
    setStatus("连接已断开", "bad");
    toast("和服务器断开了");
  };
}

async function pump() {
  if (pumping) return;
  pumping = true;
  while (inbox.length) {
    const message = inbox.shift();
    await handle(message);
  }
  pumping = false;
}

async function handle(message) {
  if (!active) return;
  try {
    if (message.type === "cipher") {
      let inner;
      try {
        inner = await decryptJson(mediaKey, message.payload);
      } catch (err) {
        rejectKey();
        return;
      }
      message = inner;
    }
    if (message.type === "key-mismatch") {
      toast("两边的私钥不一致");
      exitToLobby();
      return;
    }
    if (message.type === "hello") {
      keyReady = true;
      window.clearTimeout(keyTimer);
      await sendSecret({ type: "hello-ack", nonce: message.nonce });
      showWaiting(forceRelay ? "正在经中心服接通" : "正在接通", forceRelay ? "音视频由服务器转发" : `正在呼叫${peerName}`);
      setupPc();
      return;
    }
    if (message.type === "hello-ack") {
      if (!message.nonce || message.nonce !== pendingHello) {
        rejectKey();
        return;
      }
      keyReady = true;
      window.clearTimeout(keyTimer);
      showWaiting(forceRelay ? "正在经中心服接通" : "正在接通", forceRelay ? "音视频由服务器转发" : `正在呼叫${peerName}`);
      setupPc();
      const offer = await pc.createOffer();
      if (!active) return;
      await pc.setLocalDescription(offer);
      await sendSecret({ type: "offer", sdp: { type: pc.localDescription.type, sdp: pc.localDescription.sdp } });
      return;
    }
    if (message.type === "waiting") {
      peerName = "";
      keyReady = false;
      setStatus("等待对方加入", "wait");
      showWaiting("等待对方加入", "把房间号、链接和同一串私钥发给对方");
      return;
    }
    if (message.type === "matched") {
      peerName = message.peerName || "对方";
      forceRelay = !!message.relay && Array.isArray(message.iceServers);
      relayIceServers = forceRelay ? message.iceServers : null;
      if (message.relay && !forceRelay) toast("中心服转发还没准备好，这次仍尝试直连");
      else if (forceRelay && relayInput && !relayInput.checked) toast("这次经中心服转发");
      retryBtn.classList.add("hidden");
      keyReady = false;
      showWaiting("正在核对私钥", "两边的私钥必须完全一致");
      setStatus("正在核对私钥", "wait");
      armKeyTimer();
      if (message.initiator) {
        pendingHello = crypto.randomUUID();
        await sendSecret({ type: "hello", nonce: pendingHello });
      }
      return;
    }
    if (message.type === "offer") {
      await acceptOffer(message.sdp);
      return;
    }
    if (message.type === "answer") {
      if (!pc) return;
      await pc.setRemoteDescription(new RTCSessionDescription(message.sdp));
      attachE2EE(pc);
      await flushIce();
      return;
    }
    if (message.type === "ice") {
      if (!message.candidate) return;
      if (!pc || !pc.remoteDescription) {
        pendingCandidates.push(message.candidate);
        return;
      }
      await pc.addIceCandidate(message.candidate);
      return;
    }
    if (message.type === "peer-left") {
      peerName = "";
      window.clearTimeout(keyTimer);
      keyReady = false;
      closePc();
      stopTimer();
      soundPrompt.classList.add("hidden");
      retryBtn.classList.add("hidden");
      setStatus("对方已离开", "wait");
      showWaiting("对方已离开", "房间还在，对方重新进入后会自动接通");
      return;
    }
    if (message.type === "full") {
      kicked = true;
      toast("这个房间已经有两个人");
      exitToLobby();
      return;
    }
    if (message.type === "error") {
      toast(message.message || "出错了");
      exitToLobby();
    }
  } catch (err) {
    if (!active) return;
    console.error(err);
    if (err && err.code === "no-e2ee") {
      toast("当前浏览器不支持端到端加密，请用最新的 Chrome 或 Edge");
      exitToLobby();
      return;
    }
    toast("通话协商失败");
  }
}

async function acceptOffer(sdp) {
  if (!pc) setupPc();
  if (pc.signalingState !== "stable") {
    await pc.setLocalDescription({ type: "rollback" });
  }
  await pc.setRemoteDescription(new RTCSessionDescription(sdp));
  attachE2EE(pc);
  if (!active) return;
  await flushIce();
  const answer = await pc.createAnswer();
  await pc.setLocalDescription(answer);
  await sendSecret({ type: "answer", sdp: { type: pc.localDescription.type, sdp: pc.localDescription.sdp } });
}

function exitToLobby() {
  active = false;
  inbox.length = 0;
  peerName = "";
  forceRelay = false;
  relayIceServers = null;
  kicked = false;
  wipeKey();
  closePc();
  stopTimer();
  stopMedia();
  destroySocket();
  soundPrompt.classList.add("hidden");
  retryBtn.classList.add("hidden");
  callScreen.classList.remove("clean");
  resetPipShape();
  callScreen.classList.add("hidden");
  lobby.classList.remove("hidden");
  document.body.classList.remove("in-call");
  document.title = "视频通话";
  joinBtn.disabled = false;
  joinBtn.textContent = "进入房间";
  resetToggles();
}

function resetToggles() {
  micBtn.classList.remove("off");
  camBtn.classList.remove("off");
  micBtn.setAttribute("aria-pressed", "true");
  camBtn.setAttribute("aria-pressed", "true");
  micBtn.setAttribute("aria-label", "关闭麦克风");
  camBtn.setAttribute("aria-label", "关闭摄像头");
}

function setTrackEnabled(kind, enabled) {
  if (!localStream) return false;
  const tracks = localStream.getTracks().filter((track) => track.kind === kind);
  if (!tracks.length) return false;
  for (const track of tracks) track.enabled = enabled;
  return true;
}

async function copyText(text) {
  try {
    if (navigator.clipboard && window.isSecureContext) {
      await navigator.clipboard.writeText(text);
      return true;
    }
  } catch (err) {
    /* 走下面的兼容复制 */
  }
  const area = document.createElement("textarea");
  area.value = text;
  area.setAttribute("readonly", "");
  area.style.position = "fixed";
  area.style.left = "-9999px";
  document.body.appendChild(area);
  area.select();
  let ok = false;
  try {
    ok = document.execCommand("copy");
  } catch (err) {
    ok = false;
  }
  area.remove();
  return ok;
}

async function copyLink() {
  const link = invite.textContent || `${location.origin}/?room=${roomId}`;
  const ok = await copyText(link);
  toast(ok ? "邀请链接已复制" : "请长按下方链接复制");
}

joinForm.addEventListener("submit", async (event) => {
  event.preventDefault();
  if (joining) return;
  const room = normalizeRoom(roomInput.value);
  const secret = secretInput.value;
  const name = nameInput.value.trim().slice(0, 20);
  if (!/^[a-z0-9]{3,12}$/.test(room)) {
    roomInput.setAttribute("aria-invalid", "true");
    toast("房间号需要 3 到 12 位字母或数字");
    return;
  }
  if (secret.trim().length < 4) {
    secretInput.setAttribute("aria-invalid", "true");
    toast("私钥至少 4 位，两边要完全一致");
    return;
  }
  if (!window.isSecureContext || !crypto.subtle) {
    toast(mediaErrorText(Object.assign(new Error("insecure"), { name: "SecurityError" })));
    return;
  }
  if (!supportsE2EE()) {
    toast("当前浏览器打不开端到端加密。手机请用最新的 Safari 或 Chrome。");
    return;
  }
  joining = true;
  roomInput.value = room;
  joinBtn.disabled = true;
  joinBtn.textContent = "正在打开摄像头…";
  lobby.classList.add("hidden");
  callScreen.classList.remove("hidden");
  document.body.classList.add("in-call");
  requestAnimationFrame(() => {
    resetPipShape();
    restorePip();
  });
  showWaiting("正在打开摄像头", "请允许浏览器使用摄像头和麦克风");
  const mediaPromise = startMedia();
  try {
    mediaKey = await deriveKey(secret, room);
    rawKey = new Uint8Array(await crypto.subtle.exportKey("raw", mediaKey));
    await mediaPromise;
    if (name) localStorage.setItem("vc-name", name);
    else localStorage.removeItem("vc-name");
    roomId = room;
    roomLabel.textContent = `${room} · 加密`;
    invite.textContent = `${location.origin}/?room=${room}`;
    const url = new URL(location.href);
    url.searchParams.set("room", room);
    history.replaceState(null, "", url);
    document.title = `${room} · 视频通话`;
    active = true;
    kicked = false;
    resetToggles();
    lobby.classList.add("hidden");
    callScreen.classList.remove("hidden");
    document.body.classList.add("in-call");
    showWaiting("正在连接", "正在进入房间");
    setStatus("正在连接", "wait");
    connect(room, name);
  } catch (err) {
    toast(err && err.name === "OperationError" ? "生成密钥失败" : mediaErrorText(err));
    wipeKey();
    stopMedia();
  } finally {
    joining = false;
    joinBtn.disabled = false;
    joinBtn.textContent = "进入房间";
  }
});

randomBtn.addEventListener("click", () => {
  roomInput.value = String(Math.floor(1000 + Math.random() * 9000));
  roomInput.removeAttribute("aria-invalid");
  updateSharePreview();
  roomInput.focus();
});

roomInput.addEventListener("input", () => {
  roomInput.removeAttribute("aria-invalid");
  updateSharePreview();
});

secretInput.addEventListener("input", () => {
  secretInput.removeAttribute("aria-invalid");
});

callScreen.addEventListener("click", (event) => {
  if (!pipShape.classList.contains("hidden")) {
    if (!event.target.closest("#pip-shape")) hidePipShapes();
    return;
  }
  if (!waiting.classList.contains("hidden")) return;
  if (event.target.closest("button, a, select, label, input, textarea, #local-wrap")) return;
  callScreen.classList.toggle("clean");
});

function clampPip(left, top) {
  const bounds = callScreen.getBoundingClientRect();
  const box = localWrap.getBoundingClientRect();
  const margin = 8;
  const maxLeft = Math.max(margin, bounds.width - box.width - margin);
  const maxTop = Math.max(margin, bounds.height - box.height - margin);
  return {
    left: Math.min(Math.max(margin, left), maxLeft),
    top: Math.min(Math.max(margin, top), maxTop),
  };
}

function placePip(left, top) {
  const next = clampPip(left, top);
  localWrap.style.left = `${next.left}px`;
  localWrap.style.top = `${next.top}px`;
  localWrap.style.right = "auto";
  localWrap.style.bottom = "auto";
}

function restorePip() {
  if (callScreen.classList.contains("hidden")) return;
  let saved = null;
  try {
    saved = JSON.parse(localStorage.getItem("vc-pip") || "null");
  } catch (err) {
    saved = null;
  }
  if (!saved || typeof saved.x !== "number" || typeof saved.y !== "number") return;
  const bounds = callScreen.getBoundingClientRect();
  if (!bounds.width || !bounds.height) return;
  placePip(saved.x * bounds.width, saved.y * bounds.height);
}

function rememberPip() {
  const bounds = callScreen.getBoundingClientRect();
  const box = localWrap.getBoundingClientRect();
  if (!bounds.width || !bounds.height) return;
  localStorage.setItem(
    "vc-pip",
    JSON.stringify({
      x: (box.left - bounds.left) / bounds.width,
      y: (box.top - bounds.top) / bounds.height,
    })
  );
}

let pipDrag = null;
let pipHoldTimer = 0;
const pipShape = document.querySelector("#pip-shape");

function currentPipShape() {
  if (localWrap.classList.contains("shape-tall")) return "tall";
  if (localWrap.classList.contains("shape-wide")) return "wide";
  return "square";
}

function hidePipShapes() {
  pipShape.classList.add("hidden");
}

function resetPipShape() {
  window.clearTimeout(pipHoldTimer);
  pipHoldTimer = 0;
  localWrap.classList.remove("holding", "shape-tall", "shape-wide");
  hidePipShapes();
  pipShape.querySelectorAll("button").forEach((button) => {
    button.setAttribute("aria-pressed", String(button.dataset.shape === "square"));
  });
}

function applyPipShape(shape) {
  localWrap.classList.remove("shape-tall", "shape-wide");
  if (shape === "tall") localWrap.classList.add("shape-tall");
  if (shape === "wide") localWrap.classList.add("shape-wide");
  pipShape.querySelectorAll("button").forEach((button) => {
    button.setAttribute("aria-pressed", String(button.dataset.shape === currentPipShape()));
  });
  hidePipShapes();
  if (localWrap.style.left) {
    requestAnimationFrame(() => {
      const bounds = callScreen.getBoundingClientRect();
      const box = localWrap.getBoundingClientRect();
      placePip(box.left - bounds.left, box.top - bounds.top);
    });
  }
}

function showPipShapes() {
  pipShape.classList.remove("hidden");
  const box = localWrap.getBoundingClientRect();
  const menu = pipShape.getBoundingClientRect();
  let top = box.top - menu.height - 8;
  if (top < 8) top = box.bottom + 8;
  let left = box.left;
  if (left + menu.width > window.innerWidth - 8) left = window.innerWidth - menu.width - 8;
  pipShape.style.left = `${Math.max(8, left)}px`;
  pipShape.style.top = `${Math.max(8, top)}px`;
}

function cancelPipHold() {
  window.clearTimeout(pipHoldTimer);
  pipHoldTimer = 0;
  localWrap.classList.remove("holding");
}

function startPipHold() {
  cancelPipHold();
  localWrap.classList.add("holding");
  pipHoldTimer = window.setTimeout(() => {
    pipHoldTimer = 0;
    localWrap.classList.remove("holding");
    showPipShapes();
  }, 3000);
}

localWrap.addEventListener("pointerdown", (event) => {
  if (event.button !== 0 && event.pointerType === "mouse") return;
  if (event.target.closest("button")) return;
  const box = localWrap.getBoundingClientRect();
  pipDrag = {
    id: event.pointerId,
    dx: event.clientX - box.left,
    dy: event.clientY - box.top,
    moved: false,
    startX: event.clientX,
    startY: event.clientY,
  };
  try {
    localWrap.setPointerCapture(event.pointerId);
  } catch (err) {
    /* 个别浏览器在捕获前就松开时会拒绝 */
  }
  startPipHold();
});

localWrap.addEventListener("pointermove", (event) => {
  if (!pipDrag || event.pointerId !== pipDrag.id) return;
  if (Math.hypot(event.clientX - pipDrag.startX, event.clientY - pipDrag.startY) > 4) {
    pipDrag.moved = true;
    localWrap.classList.add("dragging");
    cancelPipHold();
  }
  if (!pipDrag.moved) return;
  const bounds = callScreen.getBoundingClientRect();
  placePip(event.clientX - bounds.left - pipDrag.dx, event.clientY - bounds.top - pipDrag.dy);
});

function finishPipDrag(event) {
  if (!pipDrag || event.pointerId !== pipDrag.id) return;
  const moved = pipDrag.moved;
  pipDrag = null;
  localWrap.classList.remove("dragging");
  cancelPipHold();
  if (!moved) return;
  rememberPip();
  event.preventDefault();
  event.stopPropagation();
}

localWrap.addEventListener("pointerup", finishPipDrag);
localWrap.addEventListener("pointercancel", finishPipDrag);
localWrap.addEventListener("click", (event) => {
  if (event.target.closest("button")) return;
  event.stopPropagation();
});
localWrap.addEventListener("contextmenu", (event) => event.preventDefault());

pipShape.addEventListener("click", (event) => {
  const button = event.target.closest("button");
  event.stopPropagation();
  if (!button) return;
  applyPipShape(button.dataset.shape || "square");
});

window.addEventListener("resize", () => {
  if (localWrap.style.left) restorePip();
});

copyBtn.addEventListener("click", () => void copyLink());

hangupBtn.addEventListener("click", () => {
  send({ type: "leave" });
  exitToLobby();
});

micBtn.addEventListener("click", () => {
  const enabled = micBtn.classList.contains("off");
  if (!setTrackEnabled("audio", enabled)) {
    toast("没有麦克风");
    return;
  }
  micBtn.classList.toggle("off", !enabled);
  micBtn.setAttribute("aria-pressed", String(enabled));
  micBtn.setAttribute("aria-label", enabled ? "关闭麦克风" : "打开麦克风");
});

camBtn.addEventListener("click", () => {
  const enabled = camBtn.classList.contains("off");
  if (!localStream || !localStream.getVideoTracks().length) {
    const deviceId = cameraSelect.value || (cameras[0] && cameras[0].deviceId);
    if (!deviceId) {
      toast("没有摄像头");
      return;
    }
    void useCamera(deviceId).then((opened) => {
      if (!opened) return;
      camBtn.classList.remove("off");
      camBtn.setAttribute("aria-pressed", "true");
      camBtn.setAttribute("aria-label", "关闭摄像头");
      localWrap.classList.remove("cam-off");
      localWrap.classList.remove("no-video");
    });
    return;
  }
  if (!setTrackEnabled("video", enabled)) {
    toast("没有摄像头");
    return;
  }
  camBtn.classList.toggle("off", !enabled);
  camBtn.setAttribute("aria-pressed", String(enabled));
  camBtn.setAttribute("aria-label", enabled ? "关闭摄像头" : "打开摄像头");
  localWrap.classList.toggle("cam-off", !enabled);
});

cameraSelect.addEventListener("change", () => {
  void useCamera(cameraSelect.value);
});

micSelect.addEventListener("change", () => {
  void useMic(micSelect.value);
});

if (resolutionInput) {
  const savedSize = localStorage.getItem("vc-size");
  if (savedSize && RESOLUTIONS[savedSize]) rememberSize(savedSize);
  resolutionInput.addEventListener("change", () => {
    rememberSize(resolutionInput.value);
  });
}

if (resolutionLive) {
  resolutionLive.addEventListener("change", () => {
    rememberSize(resolutionLive.value);
    void applyUploadLimit().then(() => {
      const size = chosenSize();
      toast(`上传已改为 ${size.height}p`);
    });
  });
}

flipBtn.addEventListener("click", async () => {
  if (!localStream || !localStream.getVideoTracks().length) return;
  if (cameras.length > 1) {
    const index = cameras.findIndex((device) => device.deviceId === currentDeviceId);
    const next = cameras[(index + 1) % cameras.length];
    await useCamera(next.deviceId);
    return;
  }
  const next = facing === "user" ? "environment" : "user";
  try {
    const extra = await navigator.mediaDevices.getUserMedia({
      video: Object.assign(videoConstraints(""), { facingMode: { exact: next } }),
      audio: false,
    });
    const newTrack = extra.getVideoTracks()[0];
    await useCamera(newTrack.getSettings().deviceId || "");
    extra.getTracks().forEach((track) => {
      if (track !== localStream.getVideoTracks()[0]) track.stop();
    });
  } catch (err) {
    toast("这个设备不能切换摄像头");
  }
});

if (navigator.mediaDevices && navigator.mediaDevices.addEventListener) {
  navigator.mediaDevices.addEventListener("devicechange", () => {
    if (localStream) void refreshCameras();
  });
}

retryBtn.addEventListener("click", async () => {
  retryBtn.classList.add("hidden");
  try {
    if (!pc) setupPc();
    if (pc.signalingState !== "stable") await pc.setLocalDescription({ type: "rollback" });
    const offer = await pc.createOffer({ iceRestart: true });
    await pc.setLocalDescription(offer);
    await sendSecret({ type: "offer", sdp: { type: pc.localDescription.type, sdp: pc.localDescription.sdp } });
    setStatus("正在重试", "wait");
    showWaiting("正在重试", "正在重新建立连接");
  } catch (err) {
    toast("重试失败，请离开后重新进入");
    retryBtn.classList.remove("hidden");
  }
});

soundPrompt.addEventListener("click", async () => {
  try {
    await remoteVideo.play();
    soundPrompt.classList.add("hidden");
  } catch (err) {
    toast("还是没能打开声音");
  }
});

window.addEventListener("pagehide", () => {
  send({ type: "leave" });
  stopMedia();
});

const params = new URLSearchParams(location.search);
const preset = params.get("room");
if (preset) roomInput.value = normalizeRoom(preset);
const savedName = localStorage.getItem("vc-name");
if (savedName) nameInput.value = savedName;
updateSharePreview();

if (!window.isSecureContext) {
  const httpsPort = location.port === "7880" ? "7879" : location.port || "7879";
  insecure.textContent = `当前地址不能打开摄像头。请改用 https://${location.hostname}:${httpsPort} 。安卓在警告页点「高级 → 继续前往」。iPhone 先打开 http://${location.hostname}:7880 安装证书。`;
  insecure.classList.remove("hidden");
}
