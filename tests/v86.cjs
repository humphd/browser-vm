// Boots the image in v86, the way the page does, and tries everything out.
// usage: node tests/v86.cjs <site folder> <folder with bzImage, initrd.zst, fs.json, files/>
const fs = require('fs'), path = require('path'), crypto = require('crypto');
const [site, image] = process.argv.slice(2).map((p) => path.resolve(p));
const HELLO = 1, APPS = 2, EXIT = 3, HALT = 4, OPEN = 10, RESIZE = 11, CLOSE = 12, DATA = 20, ACK = 21;
const buf = (p) => { const b = fs.readFileSync(p); return { buffer: b.buffer.slice(b.byteOffset, b.byteOffset + b.length) }; };

// Under Node, v86 reads the lazy files straight from disk. Note which ones it asks for.
const fetched = [];
const { readFile } = fs.promises;
fs.promises.readFile = (p, ...rest) => { fetched.push(path.basename(String(p))); return readFile(p, ...rest); };
const { V86 } = require(path.join(site, 'libv86.js'));
main();

async function main() {
    const base = image + '/';
    const started = Date.now();
    const vm = new V86({
        wasm_path: path.join(site, 'v86.wasm'),
        memory_size: 128 << 20, vga_memory_size: 2 << 20,
        bios: buf(path.join(site, 'bios/seabios.bin')), vga_bios: buf(path.join(site, 'bios/vgabios.bin')),
        bzimage: buf(path.join(image, 'bzImage')), initrd: buf(path.join(image, 'initrd.zst')),
        filesystem: fs.existsSync(path.join(image, 'fs.json')) ? { basefs: base + 'fs.json', baseurl: base + 'files/' } : {},
        virtio_console: true, autostart: true, disable_keyboard: true, disable_mouse: true, disable_speaker: true,
        cmdline: 'console=ttyS0 tsc=reliable mitigations=off random.trust_cpu=on',
    });
    let log = '', inbox = Buffer.alloc(0), queue = Buffer.alloc(0), sent = 0, flying = [];
    const out = {}, exits = {}, machine = [];
    vm.add_listener('serial0-output-byte', (b) => { log += String.fromCharCode(b); if (process.env.LOG) process.stdout.write(String.fromCharCode(b)); });
    const pump = () => {
        while (queue.length && flying.length < 8) {
            const c = queue.subarray(0, 4096); queue = queue.subarray(4096);
            sent += c.length; flying.push(sent);
            vm.bus.send('virtio-console1-input-bytes', new Uint8Array(c));
        }
    };
    const send = (ch, kind, data = Buffer.alloc(0)) => {
        const h = Buffer.from([ch, kind, data.length & 255, data.length >> 8]);
        queue = Buffer.concat([queue, h, data]); pump();
    };
    const u32 = (n) => { const b = Buffer.alloc(4); b.writeUInt32LE(n); return b; };
    vm.add_listener('virtio-console1-output-bytes', (b) => {
        inbox = Buffer.concat([inbox, b]);
        while (inbox.length >= 4 && inbox.length >= 4 + inbox.readUInt16LE(2)) {
            const [ch, kind] = inbox, p = inbox.subarray(4, 4 + inbox.readUInt16LE(2));
            inbox = inbox.subarray(4 + p.length);
            if (kind === DATA) { out[ch] = (out[ch] ?? '') + p.toString('latin1'); send(ch, ACK, u32(out[ch].length)); }
            else if (kind === ACK) { if (!ch) { const t = p.readUInt32LE(0); flying = flying.filter((e) => e > t); pump(); } }
            else if (kind === EXIT) exits[ch] = p[0];
            else machine.push([kind, p.toString()]);
        }
    });
    const done = (code) => { console.log(`${((Date.now() - started) / 1000).toFixed(1)}s total`); process.exit(code); };
    const until = async (what, cond, limit = 20) => {
        const from = Date.now();
        while (!cond()) {
            if (Date.now() - from > limit * 1000) {
                console.log(`FAIL ${what}\n--- log\n${log.slice(-1500)}\n--- output`, Object.fromEntries(Object.entries(out).map(([k, v]) => [k, v.slice(-600)])), exits);
                done(1);
            }
            await new Promise((r) => setTimeout(r, 15));
        }
        console.log(`ok   ${what} (${((Date.now() - from) / 1000).toFixed(1)}s)`);
    };
    const size = (c, r) => Buffer.from([c & 255, c >> 8, r & 255, r >> 8]);
    const open = (ch, app = '', c = 80, r = 24) => { out[ch] = ''; delete exits[ch]; send(ch, OPEN, Buffer.concat([size(c, r), Buffer.from(app)])); };
    const run = (ch, line, want, limit) => { const at = out[ch].length; send(ch, DATA, Buffer.from(line + '\r')); return until(`[${ch}] ${line}`, () => want.test(out[ch].slice(at)), limit); };

    await until('boots and says hello', () => machine.some(([k]) => k === APPS), 60);
    const apps = machine.find(([k]) => k === APPS)[1].trim().split('\n').map((l) => l.split('\t')[0]);
    console.log('     apps:', apps.join(' ') || '(none)');
    for (const ch of [1, 2, 3, 4]) { open(ch, '', 80 + ch); await until(`[${ch}] prompt`, () => /\$ $/.test(out[ch])); }
    if (!process.env.ONLY_APPS) {
    const ttys = new Set();
    for (const ch of [1, 2, 3, 4]) { await run(ch, 'tty; stty size', new RegExp(`/dev/pts/\\d+\\s+24 ${80 + ch}`)); ttys.add(/\/dev\/pts\/\d+/.exec(out[ch])[0]); }
    if (ttys.size !== 4) { console.log('FAIL terminals share a tty', ttys); done(1); }
    await run(1, 'id; uname -srm', /uid=1000\(sreehari\) gid=1000\(sreehari\)[^]*Linux 6[^]*i686/);
    await run(1, 'touch ~/x && ls -ld ~ && cat /etc/shadow', /sreehari sreehari[^]*Permission denied/);
    send(2, RESIZE, size(133, 41)); await run(2, 'stty size', /41 133/);
    const paste = Buffer.from(Array.from({ length: 12800 }, (_, i) => String(i).padStart(7, '0') + '\n').join(''));
    await run(3, 'stty -echo; echo rea""dy; cat > /tmp/p; md5sum /tmp/p', /ready/);
    await new Promise((r) => setTimeout(r, 200));
    for (let i = 0; i < paste.length; i += 2048) send(3, DATA, paste.subarray(i, i + 2048));
    send(3, DATA, Buffer.from([4]));
    await until('100 KB paste arrives intact', () => out[3].includes(crypto.createHash('md5').update(paste).digest('hex')), 40);
    await run(3, 'free -m', /Swap:/);
    console.log(out[3].slice(-300).replace(/\r/g, '').replace(/^/gm, '     '));

    }

    fetched.length = 0;
    const quit = { vim: '\x1b:q!\r', htop: 'q', nano: '\x18', nnn: 'q', helix: '\x1b:q!\r', nethack: null };
    let ch = 10;
    for (const app of apps.filter((a) => !process.env.APPS || process.env.APPS.split(',').includes(a))) {
        open(++ch, app, 100, 30);
        const before = fetched.length;
        await until(`${app} draws a screen`, () => (/\x1b\[\?1049h/.test(out[ch]) && out[ch].length > 150) || exits[ch] !== undefined, 60);
        await new Promise((r) => setTimeout(r, 1200));
        const colours = /\x1b\[[\d;]*[34]8;|\x1b\[\d*;?[34]\d/.test(out[ch]);
        console.log(`     ${out[ch].length} bytes, colour: ${colours}, fetched ${fetched.length - before} files`);
        if (process.env.SHOW) console.log(JSON.stringify(out[ch].slice(0, 1500)));
        if (exits[ch] !== undefined) { console.log(`FAIL ${app} left by itself with ${exits[ch]}`, JSON.stringify(out[ch].slice(-500))); done(1); }
        if (quit[app]) {
            // Esc and the next key in one go would read as Alt
            for (const part of quit[app].split(/(?<=\x1b)/)) { send(ch, DATA, Buffer.from(part)); await new Promise((r) => setTimeout(r, 300)); }
            await until(`${app} quits`, () => exits[ch] === 0); }
        else send(ch, CLOSE);
    }

    send(1, DATA, Buffer.from('exit 3\r')); await until('exit closes only its window', () => exits[1] === 3 && exits[2] === undefined);
    await run(2, 'echo still$((1+1))', /still2/);
    open(1, 'rm'); await until('unknown app is refused', () => exits[1] === 127);
    send(2, DATA, Buffer.from('poweroff\r')); await until('poweroff reaches the page', () => machine.some(([k]) => k === HALT));
    done(0);
}
