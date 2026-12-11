#!/usr/bin/env python3
"""Decrypt a Fidibo EPUB — the complete, verified recipe.

Reversed 2026-12-11 from com.fidibo.app (Fidibo 3.32.8, Flutter/Dart AOT),
confirmed end-to-end against a real book (عزاداران بَیَل) on a rooted device
with frida.

The chain, for any book:

  1. `GET userprofile/api/client/v1/users/contents/{uuid}/receive`
     returns `download_password` — a base64 blob (16 bytes).
  2. Unwrap it with the app-wide master key (AES-128, one block, PKCS7):

         serverPass = utf8( AES-128-ECB( key="m4n0Ma!iDoF@r5Ha" )
                              .decrypt( base64decode( blob ) )  minus padding )

     (8 chars for the test book: "LfdGVQhb".  frida's onLeave on
     DecryptionHandler.decryptPassword handed the same value over.)
  3. The section key is the prefix glued in front:

         sectionKey = "t@l&6S3!" + serverPass          (16 bytes, AES-128)

  4. Every `OEBPS/Text/*.xhtml` in the saved epub is AES-CBC encrypted with
     the FIXED iv "fedcba9876543210".  The rest of the zip (container.xml,
     content.opf, css, images) is plaintext.
  5. Each decrypted section is a HEX STRING: strip zero padding, strip the
     bidi/zero-width chars Fidibo scrubs, trim, hex-decode — real XHTML.

Usage:
    fidDecrypt.py book.epub                      # uses the captured serverPass
    fidDecrypt.py book.epub LfdGVQhb out.epub    # explicit serverPass
    fidDecrypt.py book.epub 71/ViKDJCUKWmsUvbT7fyA== out.epub
                                                 # raw blob — unwrapped first
"""
import base64
import sys
import zipfile

MASTER_KEY = b"m4n0Ma!iDoF@r5Ha"   # decryptPassword's key (frida: AES._buildParams)
SECTION_PREFIX = b"t@l&6S3!"       # decryptSection's interpolated prefix
IV = b"fedcba9876543210"           # fixed, in the binary
SCRUB = "‏‎‐‑‒–—―‖‗‌‍  ‬‭‮⁦⁧⁨⁩"
CAPTURED = "LfdGVQhb"              # serverPass of the test book

try:
    from Crypto.Cipher import AES
    from Crypto.Util.Padding import unpad
except ImportError:
    sys.exit("needs pycryptodome:  pip3 install pycryptodome")


def unwrap(blob: str) -> str:
    """download_password (base64) -> serverPass, via the master key."""
    raw = base64.b64decode(blob)
    pt = AES.new(MASTER_KEY, AES.MODE_ECB).decrypt(raw)
    try:
        pt = unpad(pt, 16)
    except ValueError:
        pt = pt.rstrip(b"\x00")
    return pt.decode("utf-8")


def decrypt_section(ct: bytes, key: bytes) -> bytes:
    c = AES.new(key, AES.MODE_CBC, IV)
    pt = c.decrypt(ct[: len(ct) // 16 * 16])
    pt = pt.rstrip(b"\x00")
    text = pt.decode("utf-8")
    for ch in SCRUB:
        text = text.replace(ch, "")
    text = text.strip()
    return bytes.fromhex(text)


def main() -> None:
    src = sys.argv[1] if len(sys.argv) > 1 else "book.epub"
    arg = sys.argv[2] if len(sys.argv) > 2 else CAPTURED
    out = sys.argv[3] if len(sys.argv) > 3 else src.replace(".epub", ".decrypted.epub")

    if len(arg) % 4 == 0 and len(arg) > 8 and "=" in arg:
        sp = unwrap(arg)
        print(f"unwrapped blob -> serverPass {sp!r}")
    else:
        sp = arg
    key = SECTION_PREFIX + sp.encode()
    print(f"section key: {key!r}")

    zin = zipfile.ZipFile(src)
    text_entries = [n for n in zin.namelist()
                    if n.startswith(("OEBPS/Text/", "EPUB/Text/"))
                    and n.endswith((".xhtml", ".xml", ".html"))]
    print(f"{src}: {len(zin.namelist())} entries, {len(text_entries)} encrypted text sections")

    zout = zipfile.ZipFile(out, "w")
    done = 0
    for info in zin.infolist():
        data = zin.read(info.filename)
        if info.filename in text_entries:
            try:
                data = decrypt_section(data, key)
                done += 1
            except Exception as e:
                print(f"  !! {info.filename}: {e}")
        zout.writestr(info, data)
    zout.close()
    print(f"decrypted {done}/{len(text_entries)} sections -> {out}")

    z = zipfile.ZipFile(out)
    first = sorted(n for n in z.namelist()
                   if n.startswith("OEBPS/Text/") and n.endswith(".xhtml"))[0]
    body = z.read(first).decode("utf-8", "replace")
    print(f"\n--- {first} (first 300 chars) ---")
    print(body[:300])


if __name__ == "__main__":
    main()