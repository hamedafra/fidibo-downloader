import json, subprocess, sys, time
import frida

# Fidibo edition of hook142.py: runs on the Windows PC (frida 17.31.1, adb next
# to it), attaches to com.fidibo.app and taps libflutter.so's SSL_read/write so
# every HTTPS body arrives as plaintext.  Usage on the PC:
#     python C:\Users\Hamed\tq\fidhook.py C:\Users\Hamed\tq\fidhook.js 180

ADB = r"C:\Users\Hamed\Android\platform-tools\adb.exe"
JS = open(sys.argv[1] if len(sys.argv) > 1 else r"C:/Users/Hamed/tq/fidhook.js").read()
WAIT = int(sys.argv[2]) if len(sys.argv) > 2 else 180
PKG = "com.fidibo.app"
OUT = r"C:/Users/Hamed/tq/fidhook.json"


def sh(a):
    r = subprocess.run([ADB] + a, capture_output=True, text=True, timeout=60)
    return (r.stdout or "").strip()


sh(["forward", "tcp:27042", "tcp:27042"])

dev = frida.get_device_manager().add_remote_device("127.0.0.1:27042")
spawned = "--spawn" in sys.argv
if spawned:
    sh(["shell", "am", "force-stop", PKG])
    pid = dev.spawn([PKG])
    print("spawned pid", pid, flush=True)
else:
    pid = int(sh(["shell", "pidof", PKG]).split()[0])
print("pid", pid, "waiting", WAIT, "s — log in / download the book NOW", flush=True)

s = dev.attach(pid)
sc = s.create_script(JS)
msgs = []


def on(m, d):
    if m.get("type") == "send":
        msgs.append(m["payload"])
        p = m["payload"]
        if p.get("tag") in ("read", "write"):
            body = (p.get("utf8") or p.get("hex") or "")[:300]
            print("SSL", p["tag"], p.get("n"), body.replace("\n", " "), flush=True)
        else:
            print("MSG", json.dumps(p)[:300], flush=True)
    else:
        print("RAW", json.dumps(m)[:400], flush=True)


sc.on("message", on)
sc.load()
if spawned:
    dev.resume(pid)
t0 = time.time()
while time.time() - t0 < WAIT:
    time.sleep(1)
with open(OUT, "w") as f:
    json.dump(msgs, f, indent=1)
print("saved", len(msgs), "to", OUT, flush=True)