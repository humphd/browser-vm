// How long an editor takes to open, and to answer each key, in v86.
// usage: node tests/latency.cjs <site folder> <image folder> <shell command> [setup command]
const fs = require('fs'), path = require('path');
const [site, image] = process.argv.slice(2, 4).map((p) => path.resolve(p));
const { V86 } = require(path.join(site, 'libv86.js'));
const buf = (p) => { const b = fs.readFileSync(p); return { buffer: b.buffer.slice(b.byteOffset, b.byteOffset + b.length) }; };
const vm = new V86({
    wasm_path: path.join(site, 'v86.wasm'), memory_size: 128 << 20, vga_memory_size: 2 << 20,
    bios: buf(path.join(site, 'bios/seabios.bin')), vga_bios: buf(path.join(site, 'bios/vgabios.bin')),
    bzimage: buf(path.join(image, 'bzImage')), initrd: buf(path.join(image, 'initrd.zst')),
    filesystem: { basefs: image + '/fs.json', baseurl: image + '/files/' },
    virtio_console: true, autostart: true, disable_keyboard: true, disable_mouse: true, disable_speaker: true,
    cmdline: 'console=ttyS0 tsc=reliable mitigations=off random.trust_cpu=on',
});
let inbox = Buffer.alloc(0), got = 0, last = 0, first = 0, text = '';
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const send = (kind, data) => vm.bus.send('virtio-console1-input-bytes', new Uint8Array([1, kind, data.length & 255, data.length >> 8, ...data]));
vm.add_listener('virtio-console1-output-bytes', (b) => {
    inbox = Buffer.concat([inbox, b]);
    while (inbox.length >= 4 && inbox.length >= 4 + inbox.readUInt16LE(2)) {
        const n = inbox.readUInt16LE(2), kind = inbox[1], p = inbox.subarray(4, 4 + n); inbox = inbox.subarray(4 + n);
        if (kind === 2) go();
        if (kind === 20) { text += p.toString(); last = performance.now(); first ||= last; got += n; const a = Buffer.alloc(4); a.writeUInt32LE(got); send(21, a); }
    }
});
// Types something; resolves with [first output, last output] once it's been quiet for a while
async function act(keys, quiet) {
    const t = performance.now(); first = 0; last = 0; send(20, Buffer.from(keys));
    while (!last || performance.now() - last < quiet) { if (performance.now() - t > 30000) return [NaN, NaN]; await sleep(1); }
    return [first - t, last - t];
}
const mid = (a) => [...a].sort((x, y) => x - y)[a.length >> 1].toFixed(0).padStart(4);
async function go() {
    send(10, [120, 0, 40, 0]); await sleep(400);
    if (process.argv[5]) await act(process.argv[5] + '\r', 400);
    const opens = [];
    for (let i = 0; i < 3; i++) {
        text = ''; const t = performance.now(); send(20, Buffer.from(process.argv[4] + '\r'));
        while (!text.includes('\x1b[?1049h')) await sleep(1);
        last = performance.now(); while (performance.now() - last < 700) await sleep(1);
        opens.push(last - t);
        if (i < 2) { await act('\x1b', 200); await act(':q!\r', 600); }
    }
    const rows = [];
    for (const [name, key, n] of [['move', 'j', 60], ['page', '\x04', 12], ['type', 'x', 60]]) {
        if (name === 'type') { await act('gg', 200); await act('i', 200); }
        const lat = []; for (let i = 0; i < n; i++) lat.push(await act(name === 'page' && i % 2 ? '\x15' : key, 60));
        rows.push(`${name} ${mid(lat.map((l) => l[0]))} then settled ${mid(lat.map((l) => l[1]))}`);
    }
    console.log(`open ${opens.map((o) => o.toFixed(0)).join(' / ')} ms | per key, ms: ${rows.join(' | ')}`);
    process.exit();
}
setTimeout(() => { console.log('timeout', JSON.stringify(text.slice(-200))); process.exit(1); }, 85000);
