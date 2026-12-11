'use strict';
/* fidcap3 — the last unknown: the MASTER KEY of decryptPassword.
 *
 * Known-plaintext pair in hand:
 *     input  "71/ViKDJCUKWmsUvbT7fyA=="  (b64 -> 16 bytes)
 *     output "LfdGVQhb"                  (8 chars, the serverPass)
 * Offline guessing failed, so take the key off the live object instead.
 *
 * decryptPassword builds  Key -> AES(key) -> Encrypter -> decryptBytes, and
 * AES._buildParams (0xae9c2c) walks exactly that chain (dae disasm):
 *
 *     w0 = mem(x1, 7)                                  // AES.field_7 = Key
 *     w1 = mem((HEAP + mem(x1,7)) , 7)                 // Key.field_7 = bytes
 *
 * so: dump the raw bytes at each level and the ASCII master key shows itself.
 * Fields are compressed 32-bit pointers; the heap base is the high half of
 * any live pointer (x1 here).
 */

function hexs(bytes) {
    return Array.from(bytes).map(function (b) { return b.toString(16).padStart(2, '0'); }).join('');
}

function readStr(p) {
    if (p.isNull() || (p.and(3).toInt32()) !== 1) return null;
    try {
        var obj = p.sub(1);
        var len = obj.add(8).readU32() >> 1;
        if (len < 1 || len > 65536) return null;
        return obj.add(0x10).readUtf8String(Math.min(len, 4096));
    } catch (e) { return null; }
}

function hexAt(p, n) {
    try { return hexs(new Uint8Array(p.readByteArray(n))); } catch (e) { return null; }
}

var app = null;

function install() {
    app = Process.findModuleByName('libapp.so');
    if (!app) return false;

    // AES._buildParams: x1 = AES instance
    Interceptor.attach(app.base.add(0xae9c2c), {
        onEnter: function (args) {
            var x1 = this.context.x1;
            var hb = x1.and('0xffffffff00000000');
            var levels = [];
            try {
                // level 1: AES.field_7 (tagged off 7 => byte +6)
                var w = x1.add(7).readU32();
                var key = hb.add(w);
                levels.push({ at: 'AES.field_7', ptr: key.toString(), hex: hexAt(key.sub(1), 48) });
                // level 2: Key.field_7
                var w2 = key.add(7).readU32();
                var b1 = hb.add(w2);
                levels.push({ at: 'Key.field_7', ptr: b1.toString(), hex: hexAt(b1.sub(1), 48) });
                // level 3: bytes.field_7 (Uint8List data)
                if ((b1.and(3).toInt32()) === 1) {
                    var w3 = b1.add(7).readU32();
                    var b2 = hb.add(w3);
                    levels.push({ at: 'bytes.field_7', ptr: b2.toString(), hex: hexAt(b2.sub(1), 48) });
                    if ((b2.and(3).toInt32()) === 1) {
                        var w4 = b2.add(7).readU32();
                        var b3 = hb.add(w4);
                        levels.push({ at: 'bytes.field_7.field_7', ptr: b3.toString(), hex: hexAt(b3.sub(1), 48) });
                    }
                }
            } catch (e) { levels.push({ err: '' + e }); }
            send({ tag: 'buildParams', levels: levels });
        }
    });

    // the mystery ctor at 0xb11484 — dump its string argument and result
    Interceptor.attach(app.base.add(0xb11484), {
        onEnter: function (args) {
            this.in0 = readStr(this.context.r1);
        },
        onLeave: function (ret) {
            send({ tag: 'ctor11484', arg: this.in0, retHex: hexAt(ret.sub(1), 32) });
        }
    });

    // and decryptPassword's own entry, for correlation
    Interceptor.attach(app.base.add(0xae9a0c), {
        onEnter: function (args) {
            send({ tag: 'decryptPassword', arg: readStr(this.context.r1) });
        },
        onLeave: function (ret) {
            send({ tag: 'decryptPassword.ret', out: readStr(ret) });
        }
    });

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