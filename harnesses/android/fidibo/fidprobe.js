'use strict';
/* fidprobe — libflutter exports no SSL_read/SSL_write, so the tap moves into
 * Dart.  Two jobs in one pass:
 *
 *  1. Scan libapp.so's data for a known pool string ("identity/api/v1/auth/
 *     verify/code") and dump the bytes in front of it — that reveals this
 *     build's Dart string layout (map word, length field, where chars start).
 *  2. Hook HttpHelper.httpGet (0x801348) and httpPost (0x877a24); at entry,
 *     try every plausible string layout on x0..x7 and print whatever decodes
 *     to printable ASCII.  The URL walks through, so the output names it.
 */

function hexs(bytes) {
    return Array.from(bytes).map(function (b) { return b.toString(16).padStart(2, '0'); }).join('');
}

var app = Process.findModuleByName('libapp.so');
send({ tag: 'info', app: app ? app.path : null, base: app ? app.base.toString() : null, size: app ? app.size : 0 });

// ---- 1. layout discovery --------------------------------------------------
var NEEDLE = 'identity/api/v1/auth/verify/code';
var needleHex = NEEDLE.split('').map(function (c) { return c.charCodeAt(0).toString(16).padStart(2, '0'); }).join('');
var hits = 0;
Process.enumerateRanges('r--').forEach(function (r) {
    if (r.size > 512 * 1024 * 1024) return;
    var isApp = r.file && r.file.path && /libapp\.so/.test(r.file.path);
    if (!isApp && r.size > 96 * 1024 * 1024) return;
    try {
        Memory.scanSync(r.base, r.size, needleHex).forEach(function (m) {
            hits++;
            if (hits > 6) return;
            var head = null;
            try { head = hexs(new Uint8Array(m.address.sub(40).readByteArray(40))); } catch (e) {}
            var tail = null;
            try { tail = hexs(new Uint8Array(m.address.add(NEEDLE.length).readByteArray(16))); } catch (e) {}
            send({ tag: 'hit', at: m.address.toString(), file: isApp, before40: head, after16: tail });
        });
    } catch (e) { /* unmapped hole inside a range: fine */ }
});
send({ tag: 'scan', needle: NEEDLE, hits: hits });

// ---- 2. live URL capture --------------------------------------------------
// Layout candidates: (length field offset, char offset, how to read length)
var LAYOUTS = [
    // the one this build uses — derived 2026-12-11 from the x2 dump of a live
    // httpGet: map@0, hash@4, length as Smi (len<<1) @8, chars @0x10
    { name: 'u32@8+chars10s1', lenOff: 8, chOff: 0x10, rd: 'U32', shift: 1 },
    { name: 'u16@A+charsE',  lenOff: 0xa, chOff: 0xe,  rd: 'U16', shift: 0 },
    { name: 'u16@A+charsE2', lenOff: 0xa, chOff: 0xe,  rd: 'U16', shift: 1 },
    { name: 'u32@A+charsE',  lenOff: 0xa, chOff: 0xe,  rd: 'U32', shift: 0 },
    { name: 'u32@A+charsE2', lenOff: 0xa, chOff: 0xe,  rd: 'U32', shift: 1 },
    { name: 'u16@C+chars10', lenOff: 0xc, chOff: 0x10, rd: 'U16', shift: 0 },
    { name: 'u32@C+chars10', lenOff: 0xc, chOff: 0x10, rd: 'U32', shift: 0 },
    { name: 'u32@C+chars10b', lenOff: 0xc, chOff: 0x10, rd: 'U32', shift: 1 },
    { name: 'u16@E+chars12', lenOff: 0xe, chOff: 0x12, rd: 'U16', shift: 0 },
    { name: 'u32@E+chars12', lenOff: 0xe, chOff: 0x12, rd: 'U32', shift: 0 },
    { name: 'u32@E+chars12b', lenOff: 0xe, chOff: 0x12, rd: 'U32', shift: 1 },
    { name: 'u64@C+chars10', lenOff: 0xc, chOff: 0x10, rd: 'U64', shift: 0 },
    { name: 'u64@C+chars10b', lenOff: 0xc, chOff: 0x10, rd: 'U64', shift: 1 },
    { name: 'u32@4+chars8',  lenOff: 4,   chOff: 8,    rd: 'U32', shift: 0 },
    { name: 'u32@4+chars8b', lenOff: 4,   chOff: 8,    rd: 'U32', shift: 1 },
    { name: 'u16@7+chars8',  lenOff: 7,   chOff: 8,    rd: 'U16', shift: 0 },
];

function tryStrings(ptrRaw, label, out, dumps) {
    var p = ptrRaw;
    if (p.isNull()) return;
    // only tagged heap objects (low bits 01)
    if ((p.and(3).toInt32()) !== 1) return;
    var obj = p.sub(1);
    try { dumps[label] = hexs(new Uint8Array(obj.readByteArray(64))); } catch (e) {}
    for (var i = 0; i < LAYOUTS.length; i++) {
        var L = LAYOUTS[i];
        try {
            var v = obj.add(L.lenOff)['read' + L.rd]();
            var len = L.shift ? (Number(v) >> L.shift) : Number(v);
            if (len >= 4 && len < 4096) {
                var s = obj.add(L.chOff).readUtf8String(Math.min(len, 512));
                if (s && /^[\x20-\x7e]{4,}$/.test(s)) {
                    out.push({ reg: label, layout: L.name, len: len, s: s.slice(0, 160) });
                }
            }
        } catch (e) {}
    }
}

var REGS = ['x0', 'x1', 'x2', 'x3', 'x4', 'x5', 'x6', 'x7'];

function hookAt(addr, where) {
    Interceptor.attach(addr, {
        onEnter: function (args) {
            var found = [];
            var raw = {};
            var dumps = {};
            for (var i = 0; i < REGS.length; i++) {
                var r = this.context[REGS[i]];
                try { raw[REGS[i]] = r.toString(); } catch (e) {}
                tryStrings(r, REGS[i], found, dumps);
            }
            send({ tag: 'call', where: where, raw: raw, strings: found, dumps: dumps });
        }
    });
}

// On spawn, libapp.so is not loaded yet at script time — poll for it.
function installHooks() {
    var app2 = Process.findModuleByName('libapp.so');
    if (!app2) return false;
    send({ tag: 'info2', base: app2.base.toString(), size: app2.size });
    hookAt(app2.base.add(0x801348), 'httpGet');
    hookAt(app2.base.add(0x877a24), 'httpPost');
    send({ tag: 'ready' });
    return true;
}

if (!installHooks()) {
    var tries = 0;
    var iv = setInterval(function () {
        tries++;
        if (installHooks() || tries > 150) clearInterval(iv);
    }, 200);
    send({ tag: 'ready', waiting: true });
}