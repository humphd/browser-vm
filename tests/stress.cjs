// Keeps one app busy in v86 to shake out emulator crashes.
// usage: node tests/stress.cjs <site folder> <image folder> <seconds> <shell command> [keys as a JS string]...
const fs = require('fs'), path = require('path');
const [site, image] = process.argv.slice(2, 4).map((p) => path.resolve(p));
const seconds = Number(process.argv[4]), command = process.argv[5], keys = process.argv.slice(6).map((k) => JSON.parse(`"${k}"`));
const { V86 } = require(path.join(site, 'libv86.js'));
const buf = (p) => { const b = fs.readFileSync(p); return { buffer: b.buffer.slice(b.byteOffset, b.byteOffset + b.length) }; };
const vm = new V86({
    wasm_path: path.join(site, 'v86.wasm'), memory_size: 128 << 20, vga_memory_size: 2 << 20,
    bios: buf(path.join(site, 'bios/seabios.bin')), vga_bios: buf(path.join(site, 'bios/vgabios.bin')),
    bzimage: buf(path.join(image, 'bzImage')), initrd: buf(path.join(image, 'initrd.zst')),
    filesystem: { basefs: image + '/fs.json', baseurl: image + '/files/' },
    virtio_console: true, autostart: true, disable_keyboard: true, disable_mouse: true, disable_speaker: true,
    disable_jit: Boolean(process.env.NOJIT), cmdline: 'console=ttyS0 tsc=reliable mitigations=off random.trust_cpu=on',
});
let inbox = Buffer.alloc(0), got = 0, start = 0, sentKeys = 0;
const send = (kind, data) => vm.bus.send('virtio-console1-input-bytes', new Uint8Array([1, kind, data.length & 255, data.length >> 8, ...data]));
const begin = Date.now();
const report = (how) => { console.log(`${how} after ${((Date.now() - (start || begin)) / 1000).toFixed(1)}s, ${sentKeys} keys, ${got} bytes drawn`); process.exit(how === 'survived' ? 0 : 1); };
for (const e of ['uncaughtException', 'unhandledRejection']) process.on(e, (x) => report('CRASHED (' + String(x.message).split('\n')[0] + ')'));
vm.add_listener('virtio-console1-output-bytes', (b) => {
    inbox = Buffer.concat([inbox, b]);
    while (inbox.length >= 4 && inbox.length >= 4 + inbox.readUInt16LE(2)) {
        const n = inbox.readUInt16LE(2), kind = inbox[1]; inbox = inbox.subarray(4 + n);
        if (kind === 2) { send(10, [120, 0, 40, 0]); setTimeout(() => send(20, Buffer.from(command + '\r')), 300); setTimeout(go, 4000); }
        if (kind === 20) { got += n; const a = Buffer.alloc(4); a.writeUInt32LE(got); send(21, a); }
        if (kind === 3) report('LEFT');
    }
});
function go() {
    start = Date.now();
    setInterval(() => { send(20, Buffer.from(keys[sentKeys++ % keys.length])); if (Date.now() - start > seconds * 1000) report('survived'); }, 60);
}
