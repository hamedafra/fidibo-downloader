'use strict';
/* fidhook — capture Fidibo's HTTPS plaintext on the rooted device.
 *
 * Fidibo is Flutter: TLS lives in libflutter.so (BoringSSL, statically linked),
 * so the tap goes on SSL_read / SSL_write there.  Dart-object parsing would be
 * the alternative; this sidesteps it entirely — every request and response
 * arrives as plain JSON.
 *
 * If libflutter exports neither symbol the script reports it and we fall back.
 */

function hexOf(buf, n) {
    try {
        return Array.from(new Uint8Array(buf.readByteArray(n)))
            .map(function (b) { return b.toString(16).padStart(2, '0'); }).join('');
    } catch (e) { return null; }
}

var lib = Process.findModuleByName('libflutter.so');
send({ tag: 'info', lib: lib ? lib.path : null, size: lib ? lib.size : 0 });

var targets = [];
var names = ['SSL_read', 'SSL_write'];
for (var i = 0; i < names.length; i++) {
    var name = names[i];
    var addr = null;
    try { addr = Module.findExportByName('libflutter.so', name); } catch (e) {}
    if (!addr && lib && typeof lib.findExportByName === 'function') {
        try { addr = lib.findExportByName(name); } catch (e) {}
    }
    send({ tag: 'export', name: name, addr: addr ? addr.toString() : null });
    if (addr) targets.push({ name: name, addr: addr });
}

var MAXD = 8192;
for (var t = 0; t < targets.length; t++) {
    (function (tg) {
        Interceptor.attach(tg.addr, {
            onEnter: function (args) {
                this.buf = args[1];
                this.max = args[2].toInt32();
                this.dir = tg.name === 'SSL_read' ? 'read' : 'write';
                this.n = 0;
            },
            onLeave: function (ret) {
                var n = ret.toInt32();
                if (n <= 0 || n > this.max) return;
                var len = Math.min(n, MAXD);
                var rec = { tag: this.dir, n: n, len: len };
                try { rec.utf8 = this.buf.readUtf8String(len); } catch (e) {}
                rec.hex = hexOf(this.buf, Math.min(n, 1024));
                send(rec);
            }
        });
    })(targets[t]);
}

send({ tag: 'ready', hooked: targets.length });