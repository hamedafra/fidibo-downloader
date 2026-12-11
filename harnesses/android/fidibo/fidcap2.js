'use strict';
/* fidcap — the capture script.  Dart string layout for this build (derived
 * from a live httpGet dump on 2026-12-11):
 *
 *     tagged ptr p (low bits 01) -> obj = p - 1
 *     obj+0x0  map (compressed, 4B)
 *     obj+0x4  hash
 *     obj+0x8  length, stored as a Smi (len << 1)
 *     obj+0xC  0
 *     obj+0x10 chars
 *
 * Fields elsewhere in objects are compressed 32-bit pointers; the heap base is
 * the high half of any known heap pointer (e.g. 0x6d00000000).
 *
 * Nets:
 *   httpGet / httpPost        -> URL (+ body-map strings for POST)
 *   updateToken/RefreshToken  -> the JWT
 *   decryptPassword/PdfPass   -> the key material when a book opens
 *   receive / fromJson        -> the /receive response fields
 *   getDownloadLink           -> episode download URL
 *   _saveEncryptedEpub        -> the local file write
 */

function hexs(bytes) {
    return Array.from(bytes).map(function (b) { return b.toString(16).padStart(2, '0'); }).join('');
}

var app = Process.findModuleByName('libapp.so');

function readStr(p) {
    if (p.isNull()) return null;
    if ((p.and(3).toInt32()) !== 1) return null;
    var obj = p.sub(1);
    try {
        var len = obj.add(8).readU32() >> 1;
        if (len < 1 || len > 65536) return null;
        var s = obj.add(0x10).readUtf8String(Math.min(len, 4096));
        if (s === null || s === undefined) return null;
        return s;
    } catch (e) { return null; }
}

// heap base from any known heap pointer
var HEAP_BASE = null;
function setHeapBase(p) {
    if (HEAP_BASE) return;
    if (!p.isNull() && (p.and(3).toInt32()) === 1) {
        HEAP_BASE = p.and('0xffffffff00000000');
    }
}

// scan a candidate object's first words for compressed pointers to strings
function mapStrings(objRaw, limit) {
    var out = [];
    if (objRaw.isNull() || !HEAP_BASE) return out;
    if ((objRaw.and(3).toInt32()) !== 1) return out;
    var obj = objRaw.sub(1);
    for (var off = 0; off < (limit || 96); off += 4) {
        try {
            var w = obj.add(off).readU32();
            if ((w & 3) === 1 && w > 0x1000) {
                var p = HEAP_BASE.add(w);
                var s = readStr(p);
                if (s && s.length >= 1 && s.length < 200) out.push({ off: off, s: s });
            }
        } catch (e) {}
    }
    return out;
}

function dumpRegs(where, regs) {
    var found = [];
    for (var i = 0; i < regs.length; i++) {
        var r = this.context[regs[i]];
        setHeapBase(r);
        var s = readStr(r);
        if (s !== null) found.push({ reg: regs[i], s: s.slice(0, 300) });
        var ms = mapStrings(r, 64);
        if (ms.length) found.push({ reg: regs[i], map: ms });
    }
    send({ tag: 'hit', where: where, found: found });
}

var R8 = ['x0', 'x1', 'x2', 'x3', 'x4', 'x5'];

function hookOff(off, where, regs) {
    Interceptor.attach(app.base.add(off), {
        onEnter: function () { dumpRegs.call(this, where, regs || R8); }
    });
}


// --- round 2: the RETURN of decryptPassword / decryptPdfPassword is the
// unwrapped serverPass string — read it in onLeave.
function hookRet(off, where) {
    Interceptor.attach(app.base.add(off), {
        onEnter: function () { this.n = (this.c = (this.c || 0) + 1); },
        onLeave: function (ret) {
            setHeapBase(ret);
            var s = readStr(ret);
            send({ tag: 'ret', where: where, n: this.c, s: s === null ? ('<null> ' + ret.toString()) : s });
        }
    });
}

function install() {
    app = Process.findModuleByName('libapp.so');
    if (!app) return false;

    // HTTP: path is x2 on httpGet/httpPost (seen live)
    hookOff(0x801348, 'httpGet', ['x2', 'x3', 'x4']);
    hookOff(0x877a24, 'httpPost', ['x2', 'x3', 'x4']);

    // token
    hookOff(0x877720, 'updateToken', R8);
    hookOff(0x877520, 'updateRefreshToken', R8);

    // key material
    hookOff(0xae9a0c, 'decryptPassword', ['x0', 'x1']);
    hookOff(0xb7b974, 'decryptPdfPassword', ['x0', 'x1']);

    // receive + model
    hookOff(0xb82abc, 'epubReceive', R8);
    hookOff(0x831f6c, 'epubReceive.fromJson', R8);
    hookOff(0x828370, 'receivedContent.fromJson', R8);

    // episode download + local save
    hookOff(0x897a18, 'getDownloadLink', R8);
    hookOff(0xb795e0, 'saveEncryptedEpub', R8);

    hookRet(0xae9a0c, 'decryptPassword');
    hookRet(0xb7b974, 'decryptPdfPassword');
    hookRet(0xae1e40, 'decryptWithFlutterCrypto');

    send({ tag: 'ready', base: app.base.toString() });
    return true;
}

if (!install()) {
    var tries = 0;
    var iv = setInterval(function () {
        tries++;
        if (install() || tries > 150) clearInterval(iv);
    }, 200);
    send({ tag: 'ready', waiting: true });
}