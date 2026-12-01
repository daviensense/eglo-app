"use strict";

globalThis.AwoxControl = class {
  constructor(message, state) {
    this.message = message;
    this.state = state;
    this.device = null;
    this.command = null;
    this.key = null;
    this.destination = null;
    this.busy = false;
    this.generation = 0;
    this.lastWrite = 0;
    this.sequence = 0;
    this.disconnected = () => {
      this.disconnect();
      this.message("BLE spojení bylo odpojeno; session klíč odstraněn.");
    };
  }

  get ready() { return !!(this.key && this.command && this.device?.gatt.connected); }

  update() {
    this.state({
      ready: this.ready, busy: this.busy, connected: !!this.device,
      protocol: this.destination?.protocol
    });
  }

  disconnect() {
    this.generation++;
    const device = this.device;
    this.device = null;
    this.command = null;
    this.destination = null;
    if (this.key) this.key.fill(0);
    this.key = null;
    if (device) {
      device.removeEventListener("gattserverdisconnected", this.disconnected);
      if (device.gatt.connected) device.gatt.disconnect();
    }
    this.update();
  }

  ensure(generation) {
    if (generation !== this.generation) throw new Error("Operace byla zrušena odpojením.");
  }

  async step(action, generation, label, timeout = 10000) {
    this.ensure(generation);
    let timer;
    try {
      const result = await Promise.race([
        action(),
        new Promise((resolve, reject) => {
          timer = setTimeout(() => reject(new Error(`${label}: časový limit vypršel.`)), timeout);
        })
      ]);
      this.ensure(generation);
      return result;
    } finally { clearTimeout(timer); }
  }

  async write(characteristic, packet, generation, label) {
    if (characteristic.properties.write) {
      await this.step(() => characteristic.writeValueWithResponse(packet), generation, label);
    } else if (characteristic.properties.writeWithoutResponse) {
      await this.step(() => characteristic.writeValueWithoutResponse(packet), generation, label);
    } else throw new Error(`${label}: charakteristika nepodporuje zápis.`);
  }

  async connect(destination, nameText, passwordText, confirmed) {
    if (this.busy || this.ready) throw new Error("Nejprve dokonči operaci nebo odpoj světlo.");
    if (!confirmed) throw new Error("Potvrď výběr správného světla a jeho MAC adresy.");
    const valid = AwoxProtocol.target(destination.protocol, destination.mac, String(destination.meshId));
    const name = AwoxProtocol.credentialBytes(nameText);
    let password = null;
    let random = null;
    let loginPacket = null;
    let reply = null;
    try {
      password = AwoxProtocol.credentialBytes(passwordText);
      if (!globalThis.isSecureContext || !navigator.bluetooth || !crypto.subtle) {
        throw new Error("Vyžadován Edge, Web Bluetooth a zabezpečený kontext localhost.");
      }
      this.disconnect();
      this.busy = true;
      this.update();
      const generation = this.generation;
      const selected = await navigator.bluetooth.requestDevice({
        acceptAllDevices: true,
        optionalServices: ["00010203-0405-0607-0809-0a0b0c0d1910"]
      });
      this.ensure(generation);
      this.device = selected;
      selected.addEventListener("gattserverdisconnected", this.disconnected);
      this.update();
      this.message("Připojuji GATT. Přihlášení neprovádí změnu párování.");
      const server = await this.step(() => selected.gatt.connect().then(server => {
        if (generation !== this.generation && server.connected && this.device !== selected) {
          selected.gatt.disconnect();
        }
        return server;
      }), generation, "GATT spojení", 20000);
      const service = await this.step(() => server.getPrimaryService(
        "00010203-0405-0607-0809-0a0b0c0d1910"), generation, "AwoX služba");
      const pairing = await this.step(() => service.getCharacteristic(
        "00010203-0405-0607-0809-0a0b0c0d1914"), generation, "Přihlašovací charakteristika");
      if (!pairing.properties.read) throw new Error("1914 nepodporuje čtení odpovědi.");
      this.command = await this.step(() => service.getCharacteristic(
        "00010203-0405-0607-0809-0a0b0c0d1912"), generation, "Příkazová charakteristika");
      if (!this.command.properties.write && !this.command.properties.writeWithoutResponse) {
        throw new Error("1912 nepodporuje zápis příkazů.");
      }
      random = crypto.getRandomValues(new Uint8Array(8));
      loginPacket = await AwoxProtocol.loginPacket(name, password, random);
      await this.write(pairing, loginPacket, generation, "Mesh přihlášení");
      const deadline = performance.now() + 15000;
      while (performance.now() < deadline) {
        const value = await this.step(() => pairing.readValue(), generation, "Odpověď přihlášení", 3000);
        reply = new Uint8Array(value.buffer, value.byteOffset, value.byteLength).slice();
        if (reply[0] === 0x0e || (reply[0] === 0x0d && reply.length >= 9)) break;
        reply.fill(0);
        reply = null;
        await new Promise(resolve => setTimeout(resolve, 250));
        this.ensure(generation);
      }
      if (!reply) throw new Error("Světlo nevrátilo použitelnou odpověď přihlášení.");
      const key = await AwoxProtocol.sessionKey(name, password, random, reply);
      if (generation !== this.generation || !selected.gatt.connected) {
        key.fill(0);
        throw new Error("Spojení zaniklo během přihlášení.");
      }
      this.key = key;
      this.destination = valid;
      const initial = crypto.getRandomValues(new Uint8Array(3));
      this.sequence = ((initial[0] | (initial[1] << 8) | (initial[2] << 16)) % 0xfffffe) + 1;
      this.lastWrite = 0;
      this.message("Mesh přihlášení přijato (0x0d). Ovládání připraveno; stav světla zatím nepotvrzen.");
    } catch (error) {
      this.disconnect();
      throw error;
    } finally {
      name.fill(0);
      if (password) password.fill(0);
      if (random) random.fill(0);
      if (loginPacket) loginPacket.fill(0);
      if (reply) reply.fill(0);
      passwordText = "";
      this.busy = false;
      this.update();
    }
  }

  async power(on) {
    if (typeof on !== "boolean") throw new Error("Neplatný stav světla.");
    return this.send(
      (key, destination, sequence) => AwoxProtocol.powerPacket(key, destination, on, sequence),
      on ? "Zapnutí" : "Vypnutí");
  }

  async setting(kind, value) {
    const setting = AwoxProtocol.lightSetting(kind, value);
    return this.send(
      (key, destination, sequence) => AwoxProtocol.settingPacket(key, destination, kind, value, sequence),
      setting.label);
  }

  async send(build, label) {
    if (this.busy) throw new Error("Probíhá jiná operace; příkaz nebyl přidán do fronty.");
    if (!this.ready) throw new Error("Nejprve se přihlas ke světlu.");
    this.busy = true;
    this.update();
    const generation = this.generation;
    let packet = null;
    try {
      // A measured safety gap for the newer firmware; not a fixed one-second group delay.
      while (this.lastWrite && performance.now() - this.lastWrite < 340) {
        const wait = Math.ceil(340 - (performance.now() - this.lastWrite));
        await new Promise(resolve => setTimeout(resolve, wait));
        this.ensure(generation);
      }
      this.ensure(generation);
      if (this.sequence >= 0xffffff) throw new Error("Pořadové číslo vyčerpáno; znovu se přihlas.");
      packet = await build(this.key, this.destination, ++this.sequence);
      await this.write(this.command, packet, generation, "Příkaz světlu");
      this.lastWrite = performance.now();
      this.message(`${label}: zápis ${packet.length} bajtů dokončen. Reakci ověř pohledem; GATT zápis není potvrzení stavu.`);
    } catch (error) {
      this.disconnect();
      throw error;
    } finally {
      if (packet) packet.fill(0);
      this.busy = false;
      this.update();
    }
  }
};
