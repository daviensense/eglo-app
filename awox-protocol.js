"use strict";

globalThis.AwoxProtocol = (() => {
  function sized(value, size, label) {
    if (!(value instanceof Uint8Array) || value.length > size) {
      throw new Error(`${label}: neplatná délka bajtů.`);
    }
    const output = new Uint8Array(size);
    output.set(value);
    return output;
  }

  function credentialBytes(text) {
    if (typeof text !== "string" || text === "(skryto)") {
      throw new Error("Zadej skutečné mesh údaje, nikoli hodnotu (skryto).");
    }
    const bytes = new TextEncoder().encode(text);
    if (!bytes.length || bytes.length > 16) {
      bytes.fill(0);
      throw new Error("Mesh název i heslo musí mít 1–16 bajtů UTF-8.");
    }
    return bytes;
  }

  async function attEncrypt(key, value) {
    const reversedKey = sized(key, 16, "AES klíč").reverse();
    const reversedValue = sized(value, 16, "AES blok").reverse();
    let encrypted = null;
    try {
      const imported = await crypto.subtle.importKey("raw", reversedKey, "AES-CBC", false, ["encrypt"]);
      // With a zero IV, the first CBC block is exactly ECB; ignore the padding block.
      encrypted = new Uint8Array(await crypto.subtle.encrypt(
        { name: "AES-CBC", iv: new Uint8Array(16) }, imported, reversedValue));
      return encrypted.slice(0, 16).reverse();
    } finally {
      reversedKey.fill(0);
      reversedValue.fill(0);
      if (encrypted) encrypted.fill(0);
    }
  }

  function combine(name, password) {
    const combined = sized(name, 16, "Mesh název");
    const paddedPassword = sized(password, 16, "Mesh heslo");
    for (let i = 0; i < 16; i++) combined[i] ^= paddedPassword[i];
    paddedPassword.fill(0);
    return combined;
  }

  async function loginPacket(name, password, random) {
    if (!(random instanceof Uint8Array) || random.length !== 8) {
      throw new Error("Přihlášení vyžaduje 8 náhodných bajtů.");
    }
    const combined = combine(name, password);
    let proof = null;
    try {
      proof = await attEncrypt(random, combined);
      const packet = new Uint8Array(17);
      packet[0] = 0x0c;
      packet.set(random, 1);
      packet.set(proof.subarray(0, 8), 9);
      return packet;
    } finally {
      combined.fill(0);
      if (proof) proof.fill(0);
    }
  }

  async function sessionKey(name, password, random, reply) {
    if (reply[0] === 0x0e) {
      throw new Error("Světlo odmítlo přihlášení (0x0e). Zkontroluj mesh heslo pro vybranou službu; někdy je nutné odpojení a nový pokus.");
    }
    if (random.length !== 8 || reply.length < 9 || reply[0] !== 0x0d) {
      throw new Error("Neplatná odpověď na přihlášení.");
    }
    const combined = combine(name, password);
    const bothRandoms = new Uint8Array(16);
    bothRandoms.set(random);
    bothRandoms.set(reply.subarray(1, 9), 8);
    try { return await attEncrypt(combined, bothRandoms); }
    finally { combined.fill(0); bothRandoms.fill(0); }
  }

  function target(protocol, mac, meshId) {
    if (!["mesh", "zigbee"].includes(protocol)) throw new Error("Vyber známý protokol.");
    if (typeof mac !== "string" || !/^([0-9a-f]{2}:){5}[0-9a-f]{2}$/i.test(mac)) {
      throw new Error("MAC musí mít formát AA:BB:CC:DD:EE:FF.");
    }
    if (typeof meshId !== "string" || !/^\d+$/.test(meshId)) {
      throw new Error("Mesh ID musí být celé desetinné číslo.");
    }
    const id = Number(meshId);
    if (!Number.isInteger(id) || id < 1 || id > 65534) {
      throw new Error("Mesh ID musí být 1–65534; nulová a broadcast adresa nejsou povolené.");
    }
    return Object.freeze({ protocol, mac: mac.toLowerCase(), meshId: id });
  }

  function crc8(bytes) {
    let crc = 0;
    for (const byte of bytes) {
      crc ^= byte;
      for (let i = 0; i < 8; i++) crc = (crc >> 1) ^ ((crc & 1) ? 0x6c : 0);
    }
    return crc;
  }

  async function powerPacket(key, destination, on, sequence) {
    if (!(key instanceof Uint8Array) || key.length !== 16 || typeof on !== "boolean") {
      throw new Error("Příkaz vyžaduje platný session klíč a stav zapnuto/vypnuto.");
    }
    const valid = target(destination.protocol, destination.mac, String(destination.meshId));
    if (valid.protocol === "zigbee") {
      return connectZPacket(key, valid, 6, 0, new Uint8Array([on ? 1 : 0]));
    }
    return classicPacket(key, valid, 0xd0, new Uint8Array([on ? 1 : 0]), sequence);
  }

  function lightSetting(kind, value) {
    if (kind === "rgb") {
      if (typeof value !== "string" || !/^#[0-9a-f]{6}$/i.test(value)) {
        throw new Error("RGB barva musí mít formát #RRGGBB.");
      }
      const channels = value.slice(1).match(/../g).map(part => parseInt(part, 16));
      return { opcode: 0xe2, data: new Uint8Array([4, ...channels]), label: `RGB ${value.toUpperCase()}` };
    }
    const ranges = {
      whiteBrightness: [1, 100, 0xf1, "Jas bílé"],
      whiteTemperature: [0, 100, 0xf0, "Poloha teploty bílé"],
      colorBrightness: [10, 100, 0xf2, "Jas RGB"]
    };
    if (!Object.hasOwn(ranges, kind)) throw new Error("Neznámé nastavení světla.");
    const [min, max, opcode, label] = ranges[kind];
    if (!Number.isInteger(value) || value < min || value > max) {
      throw new Error(`${label}: zadej celé číslo ${min}–${max} %.`);
    }
    const native = kind === "colorBrightness" ? value : Math.round(value * 127 / 100);
    return { opcode, data: new Uint8Array([native]), label: `${label} ${value} %` };
  }

  async function settingPacket(key, destination, kind, value, sequence) {
    const valid = target(destination.protocol, destination.mac, String(destination.meshId));
    const setting = lightSetting(kind, value);
    if (valid.protocol === "zigbee") {
      if (kind === "whiteBrightness" || kind === "colorBrightness") {
        const brightness = 2 + Math.round(252 * value / 100);
        return connectZPacket(key, valid, 8, 0, new Uint8Array([4, brightness, 2, 0, 0, 0, 0]));
      }
      if (kind === "whiteTemperature") {
        const scaled = 301 * value;
        const whole = Math.floor(scaled / 100);
        const remainder = scaled % 100;
        const mired = 153 + whole + (remainder > 50 || (remainder === 50 && whole % 2) ? 1 : 0);
        return connectZPacket(key, valid, 0, 3, new Uint8Array([10, mired & 255, mired >> 8, 2, 0]));
      }
      const [r, g, b] = Array.from(setting.data.subarray(1), channel => channel / 255);
      const max = Math.max(r, g, b), min = Math.min(r, g, b), delta = max - min;
      const lightness = (max + min) / 2;
      const saturation = delta ? delta / (1 - Math.abs(2 * lightness - 1)) : 0;
      let hue = 0;
      if (delta) {
        if (max === r) hue = ((g - b) / delta) % 6;
        else if (max === g) hue = (b - r) / delta + 2;
        else hue = (r - g) / delta + 4;
        hue = (hue + 6) % 6;
      }
      return connectZPacket(key, valid, 0, 3,
        new Uint8Array([6, Math.floor(hue * 254 / 6), Math.floor(saturation * 254), 2, 0]));
    }
    return classicPacket(key, valid, setting.opcode, setting.data, sequence);
  }

  async function connectZPacket(key, valid, opcodeHigh, opcodeLow, data) {
    if (!(key instanceof Uint8Array) || key.length !== 16) {
      throw new Error("Příkaz vyžaduje platný session klíč.");
    }
    const body = new Uint8Array(6 + data.length);
    body.set([data.length + 5, valid.meshId >> 8, valid.meshId & 255, 1, opcodeHigh, opcodeLow]);
    body.set(data, 6);
    const plain = new Uint8Array(16);
    plain[0] = crc8(body);
    plain.set(body, 1);
    try {
      const packet = new Uint8Array(17);
      packet[0] = (valid.meshId >> 8) === 0x80 ? 1 : 0;
      packet.set(await attEncrypt(key, plain), 1);
      return packet;
    } finally { plain.fill(0); }
  }

  async function classicPacket(key, valid, opcode, data, sequence) {
    if (!(key instanceof Uint8Array) || key.length !== 16) {
      throw new Error("Příkaz vyžaduje platný session klíč.");
    }
    if (!Number.isInteger(sequence) || sequence < 1 || sequence > 0xffffff) {
      throw new Error("Neplatné pořadové číslo příkazu.");
    }
    const serial = new Uint8Array([sequence & 255, (sequence >> 8) & 255, sequence >> 16]);
    const macBytes = Uint8Array.from(valid.mac.split(":"), part => parseInt(part, 16)).reverse();
    const nonce = new Uint8Array(8);
    nonce.set(macBytes.subarray(0, 4));
    nonce[4] = 1;
    nonce.set(serial, 5);
    const payload = new Uint8Array(15);
    payload.set([valid.meshId & 255, valid.meshId >> 8, opcode, 0x60, 1]);
    payload.set(data, 5);
    const checkBase = new Uint8Array(16);
    checkBase.set(nonce);
    checkBase[8] = payload.length;
    const counter = new Uint8Array(16);
    counter.set(nonce, 1);
    let firstCheck = null;
    let check = null;
    let stream = null;
    try {
      firstCheck = await attEncrypt(key, checkBase);
      for (let i = 0; i < payload.length; i++) firstCheck[i] ^= payload[i];
      check = await attEncrypt(key, firstCheck);
      stream = await attEncrypt(key, counter);
      const packet = new Uint8Array(20);
      packet.set(serial);
      packet.set(check.subarray(0, 2), 3);
      for (let i = 0; i < 15; i++) packet[5 + i] = payload[i] ^ stream[i];
      return packet;
    } finally {
      payload.fill(0);
      checkBase.fill(0);
      counter.fill(0);
      if (firstCheck) firstCheck.fill(0);
      if (check) check.fill(0);
      if (stream) stream.fill(0);
    }
  }

  return Object.freeze({
    credentialBytes, attEncrypt, loginPacket, sessionKey, target, crc8, powerPacket, lightSetting, settingPacket
  });
})();
