"""Line-by-line Python mirror of Deskport's Swift RFB core, used to verify protocol logic
against a real VNC server. Each function corresponds to the Swift function of the same name."""
import socket, struct, zlib, io, sys, time
from PIL import Image

# ---- DES (mirror of DES.swift; tables parsed from the Swift source) ----
import re
import os
_src = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), '../../Deskport/RFB/DES.swift')).read()
def _table(name):
    m = re.search(r'static let %s: \[[A-Za-z0-9\[\]]+\] = \[(.*?)\n    \]' % name, _src, re.S)
    return [int(x) for x in re.findall(r'\d+', m.group(1))]
IP, FP, E, P, PC1, PC2 = (_table(n) for n in ["IP", "FP", "E", "P", "PC1", "PC2"])
SHIFTS = [int(x) for x in re.findall(r'\d+', re.search(r'SHIFTS: \[Int\] = \[(.*?)\]', _src).group(1))]
_S = _table("SBOX"); SBOX = [_S[i*64:(i+1)*64] for i in range(8)]

def permute(v, t, bits):
    o = 0
    for p in t: o = (o << 1) | ((v >> (bits - p)) & 1)
    return o
def keySchedule(key):
    pc1 = permute(key, PC1, 64); c = (pc1 >> 28) & 0xFFFFFFF; d = pc1 & 0xFFFFFFF; out = []
    for s in SHIFTS:
        c = ((c << s) | (c >> (28 - s))) & 0xFFFFFFF; d = ((d << s) | (d >> (28 - s))) & 0xFFFFFFF
        out.append(permute((c << 28) | d, PC2, 56))
    return out
def encryptBlock(block, subkeys):
    ip = permute(block, IP, 64); l = ip >> 32; r = ip & 0xFFFFFFFF
    for k in subkeys:
        e = permute(r, E, 32) ^ k; so = 0
        for i in range(8):
            six = (e >> (42 - 6*i)) & 0x3F; row = ((six & 0x20) >> 4) | (six & 1); col = (six >> 1) & 0xF
            so = (so << 4) | SBOX[i][row*16 + col]
        f = permute(so, P, 32); l, r = r, l ^ f
    return permute((r << 32) | l, FP, 64)
def reverseBits(b):
    r = 0
    for _ in range(8): r = (r << 1) | (b & 1); b >>= 1
    return r
def vncResponse(challenge, password):
    kb = [0]*8
    for i, ch in enumerate(password[:8]): kb[i] = reverseBits(ord(ch) & 0xFF)
    key = int.from_bytes(bytes(kb), 'big'); sk = keySchedule(key)
    return b''.join(encryptBlock(int.from_bytes(challenge[i*8:i*8+8], 'big'), sk).to_bytes(8, 'big') for i in range(2))

# ---- Reader ----
class Reader:
    def __init__(self, sock): self.s = sock; self.buf = b''
    def bytes(self, n):
        while len(self.buf) < n:
            chunk = self.s.recv(262144)
            if not chunk: raise EOFError("closed")
            self.buf += chunk
        out, self.buf = self.buf[:n], self.buf[n:]
        return out
    def u8(self): return self.bytes(1)[0]
    def u16(self): return struct.unpack('>H', self.bytes(2))[0]
    def u32(self): return struct.unpack('>I', self.bytes(4))[0]
    def s32(self): return struct.unpack('>i', self.bytes(4))[0]
    def pixel(self): return struct.unpack('<I', self.bytes(4))[0]
    def compactLength(self):
        b = self.u8(); length = b & 0x7F
        if b & 0x80:
            b = self.u8(); length |= (b & 0x7F) << 7
            if b & 0x80:
                b = self.u8(); length |= b << 14
        return length

# ---- Framebuffer (list of UInt32) ----
class FB:
    def __init__(self, w, h): self.w = w; self.h = h; self.px = [0]*(w*h)
    def fill(self, x, y, w, h, c):
        for row in range(h):
            o = (y+row)*self.w + x; self.px[o:o+w] = [c]*w
    def blit(self, x, y, w, h, src):
        for row in range(h):
            o = (y+row)*self.w + x; self.px[o:o+w] = src[row*w:(row+1)*w]
    def image(self):
        b = bytearray()
        for v in self.px: b += bytes(((v >> 16) & 0xFF, (v >> 8) & 0xFF, v & 0xFF))
        return Image.frombytes('RGB', (self.w, self.h), bytes(b))

def le32(b, o): return b[o] | b[o+1] << 8 | b[o+2] << 16 | b[o+3] << 24

# ---- BasicDecoders ----
def raw(r, fb, x, y, w, h):
    d = r.bytes(w*h*4); fb.blit(x, y, w, h, [le32(d, i*4) for i in range(w*h)])
def copyRect(r, fb, x, y, w, h):
    sx = r.u16(); sy = r.u16()
    assert sx + w <= fb.w and sy + h <= fb.h
    rows = list(reversed(range(h))) if sy < y else list(range(h))
    for row in rows:
        s = (sy+row)*fb.w + sx; d = (y+row)*fb.w + x
        fb.px[d:d+w] = fb.px[s:s+w]
def rre(r, fb, x, y, w, h):
    count = r.u32(); bg = r.pixel(); p = r.bytes(count*12)
    fb.fill(x, y, w, h, bg)
    for i in range(count):
        o = i*12; color = le32(p, o)
        sx = p[o+4] << 8 | p[o+5]; sy = p[o+6] << 8 | p[o+7]
        sw = min(p[o+8] << 8 | p[o+9], w - sx); sh = min(p[o+10] << 8 | p[o+11], h - sy)
        if sw > 0 and sh > 0: fb.fill(x+sx, y+sy, sw, sh, color)
def hextile(r, fb, x, y, w, h):
    bg = fg = 0
    ty = y
    while ty < y+h:
        th = min(16, y+h-ty); tx = x
        while tx < x+w:
            tw = min(16, x+w-tx); sub = r.u8()
            if sub & 1:
                d = r.bytes(tw*th*4); fb.blit(tx, ty, tw, th, [le32(d, i*4) for i in range(tw*th)])
            else:
                if sub & 2: bg = r.pixel()
                if sub & 4: fg = r.pixel()
                n = 0; coloured = bool(sub & 0x10)
                if sub & 8: n = r.u8()
                p = r.bytes(n*(6 if coloured else 2)) if n else b''
                fb.fill(tx, ty, tw, th, bg); o = 0
                for _ in range(n):
                    color = fg
                    if coloured: color = le32(p, o); o += 4
                    xy = p[o]; wh = p[o+1]; o += 2
                    sx = xy >> 4; sy = xy & 15; sw = min((wh >> 4)+1, tw-sx); sh = min((wh & 15)+1, th-sy)
                    if sw > 0 and sh > 0: fb.fill(tx+sx, ty+sy, sw, sh, color)
            tx += 16
        ty += 16

# ---- ZRLE ----
class Cursor:
    def __init__(self, b): self.b = b; self.pos = 0
    def u8(self):
        assert self.pos < len(self.b); v = self.b[self.pos]; self.pos += 1; return v
    def cpixel(self):
        assert self.pos + 3 <= len(self.b); b = self.b; p = self.pos
        v = b[p] | b[p+1] << 8 | b[p+2] << 16; self.pos += 3; return v
    def runLength(self):
        length = 1
        while True:
            b = self.u8(); length += b
            if b != 255: break
        return length
class ZRLEDecoder:
    def __init__(self): self.z = zlib.decompressobj()
    def decode(self, r, fb, x, y, w, h):
        length = r.u32(); data = self.z.decompress(r.bytes(length)); c = Cursor(data)
        ty = y
        while ty < y+h:
            th = min(64, y+h-ty); tx = x
            while tx < x+w:
                tw = min(64, x+w-tx); tile = self.decodeTile(c, tw, th); fb.blit(tx, ty, tw, th, tile); tx += 64
            ty += 64
    def decodeTile(self, c, tw, th):
        total = tw*th; out = [0]*total; pal = [0]*128; sub = c.u8()
        if sub == 0:
            for i in range(total): out[i] = c.cpixel()
        elif sub == 1:
            col = c.cpixel(); out = [col]*total
        elif 2 <= sub <= 16:
            for i in range(sub): pal[i] = c.cpixel()
            bits = 1 if sub == 2 else (2 if sub <= 4 else 4); mask = (1 << bits)-1; rowBytes = (tw*bits+7)//8
            for yy in range(th):
                rowStart = c.pos + yy*rowBytes
                for xx in range(tw):
                    bo = xx*bits; byte = c.b[rowStart + (bo >> 3)]; shift = 8 - bits - (bo & 7)
                    out[yy*tw+xx] = pal[(byte >> shift) & mask]
            c.pos += rowBytes*th
        elif sub == 128:
            i = 0
            while i < total:
                col = c.cpixel(); run = c.runLength(); assert i+run <= total
                out[i:i+run] = [col]*run; i += run
        elif 130 <= sub <= 255:
            size = sub - 128
            for i in range(size): pal[i] = c.cpixel()
            i = 0
            while i < total:
                b = c.u8(); col = pal[b & 0x7F]
                if b & 0x80:
                    run = c.runLength(); assert i+run <= total; out[i:i+run] = [col]*run; i += run
                else:
                    out[i] = col; i += 1
        else:
            raise ValueError("bad subencoding %d" % sub)
        return out

# ---- Tight ----
def rgb(r_, g, b): return r_ << 16 | g << 8 | b
class TightDecoder:
    def __init__(self): self.streams = [zlib.decompressobj() for _ in range(4)]; self.stats = {}
    def decode(self, r, fb, x, y, w, h):
        control = r.u8()
        for i in range(4):
            if control & (1 << i): self.streams[i] = zlib.decompressobj()
        typ = control >> 4
        if typ == 0x08:
            self.stats['fill'] = self.stats.get('fill', 0)+1
            c = r.bytes(3); fb.fill(x, y, w, h, rgb(c[0], c[1], c[2])); return
        if typ == 0x09:
            self.stats['jpeg'] = self.stats.get('jpeg', 0)+1
            length = r.compactLength(); data = r.bytes(length)
            im = Image.open(io.BytesIO(data)).convert('RGB'); assert im.size == (w, h)
            b = im.tobytes(); fb.blit(x, y, w, h, [rgb(b[i*3], b[i*3+1], b[i*3+2]) for i in range(w*h)]); return
        assert typ < 0x08
        streamID = typ & 3; filt = 0
        if typ & 4: filt = r.u8()
        palette = [0]*256; paletteSize = 0
        if filt == 0: dataSize = w*h*3
        elif filt == 1:
            paletteSize = r.u8()+1; p = r.bytes(paletteSize*3)
            for i in range(paletteSize): palette[i] = rgb(p[i*3], p[i*3+1], p[i*3+2])
            dataSize = ((w+7)//8)*h if paletteSize == 2 else w*h
        elif filt == 2: dataSize = w*h*3
        else: raise ValueError("filter %d" % filt)
        self.stats[('copy', 'palette', 'gradient')[filt]] = self.stats.get(('copy', 'palette', 'gradient')[filt], 0)+1
        if dataSize < 12: data = r.bytes(dataSize)
        else:
            length = r.compactLength(); data = self.streams[streamID].decompress(r.bytes(length))
            assert len(data) == dataSize, (len(data), dataSize)
        out = [0]*(w*h)
        if filt == 1:
            if paletteSize == 2:
                rowBytes = (w+7)//8; c0, c1 = palette[0], palette[1]
                for yy in range(h):
                    for xx in range(w):
                        bit = (data[yy*rowBytes + (xx >> 3)] >> (7 - (xx & 7))) & 1
                        out[yy*w+xx] = c0 if bit == 0 else c1
            else:
                for i in range(w*h): out[i] = palette[data[i]]
        elif filt == 2:
            self.applyGradient(data, w, h, out)
        else:
            for i in range(w*h): out[i] = rgb(data[i*3], data[i*3+1], data[i*3+2])
        fb.blit(x, y, w, h, out)
    def applyGradient(self, data, w, h, out):
        prev = [0]*(w*3); pix = [0, 0, 0]
        for yy in range(h):
            rd = yy*w*3
            pix[0] = (prev[0] + data[rd]) & 0xFF; pix[1] = (prev[1] + data[rd+1]) & 0xFF; pix[2] = (prev[2] + data[rd+2]) & 0xFF
            leftUp = (prev[0], prev[1], prev[2])
            prev[0], prev[1], prev[2] = pix
            out[yy*w] = rgb(*pix)
            for xx in range(1, w):
                i = xx*3; up = (prev[i], prev[i+1], prev[i+2])
                e = [up[k] + pix[k] - leftUp[k] for k in range(3)]
                e = [0 if v < 0 else (255 if v > 255 else v) for v in e]
                pix = [(e[k] + data[rd+i+k]) & 0xFF for k in range(3)]
                leftUp = up
                prev[i], prev[i+1], prev[i+2] = pix
                out[yy*w+xx] = rgb(*pix)

# ---- Client (mirror of RFBClient.swift) ----
class Client:
    def __init__(self, host, port, password, encodings):
        self.s = socket.create_connection((host, port)); self.r = Reader(self.s)
        self.password = password; self.encodings = encodings
        self.zrle = ZRLEDecoder(); self.tight = TightDecoder(); self.cursor = None; self.encCount = {}
    def send(self, b): self.s.sendall(bytes(b))
    def handshake(self):
        r = self.r; banner = r.bytes(12).decode('ascii'); assert banner.startswith('RFB ')
        major, minor = (int(v) for v in banner[4:].strip().split('.'))
        minorUsed = 8 if (major > 3 or (major == 3 and minor >= 8)) else (7 if minor == 7 else 3)
        self.send(("RFB 003.00%d\n" % minorUsed).encode())
        n = r.u8(); offered = list(r.bytes(n))
        st = 1 if 1 in offered else (2 if 2 in offered else (16 if 16 in offered else None))
        assert st, offered; self.send([st])
        if st == 2:
            ch = r.bytes(16); self.send(vncResponse(ch, self.password))
            res = r.u32()
            if res != 0: raise PermissionError(r.bytes(r.u32()).decode())
        self.send([1])
        w = r.u16(); h = r.u16(); r.bytes(16); name = r.bytes(r.u32()).decode()
        self.fb = FB(w, h)
        pf = [32, 24, 0, 1, 0, 255, 0, 255, 0, 255, 16, 8, 0, 0, 0, 0]
        self.send([0, 0, 0, 0] + pf)
        msg = [2, 0] + list(struct.pack('>H', len(self.encodings)))
        for e in self.encodings: msg += list(struct.pack('>i', e))
        self.send(msg)
        self.requestUpdate(False)
        return name, w, h
    def requestUpdate(self, inc):
        self.send([3, 1 if inc else 0] + list(struct.pack('>HHHH', 0, 0, self.fb.w, self.fb.h)))
    def readMessage(self):
        r = self.r; t = r.u8()
        if t == 0: self.readFramebufferUpdate(); self.requestUpdate(True); return 'update'
        if t == 1: r.u8(); r.u16(); n = r.u16(); r.bytes(n*6); return 'cmap'
        if t == 2: return 'bell'
        if t == 3: r.bytes(3); l = r.s32(); return ('clip', r.bytes(abs(l)).decode('latin-1'))
        if t == 150: return 'eocu'
        if t == 248: r.bytes(3); r.u32(); r.bytes(r.u8()); return 'fence'
        raise ValueError("unknown msg %d" % t)
    def readFramebufferUpdate(self):
        r = self.r; r.u8(); count = r.u16(); i = 0
        while i < count:
            i += 1
            x, y, w, h = r.u16(), r.u16(), r.u16(), r.u16(); enc = r.s32()
            self.encCount[enc] = self.encCount.get(enc, 0)+1
            if enc == -224: return
            if enc == -223: self.fb = FB(w, h); continue
            if enc == -308:
                n = r.u8(); r.bytes(3+n*16)
                if (w, h) != (self.fb.w, self.fb.h): self.fb = FB(w, h)
                continue
            if enc == -239: self.readCursor(r, x, y, w, h); continue
            assert x+w <= self.fb.w and y+h <= self.fb.h
            {0: lambda: raw(r, self.fb, x, y, w, h), 1: lambda: copyRect(r, self.fb, x, y, w, h),
             2: lambda: rre(r, self.fb, x, y, w, h), 5: lambda: hextile(r, self.fb, x, y, w, h),
             16: lambda: self.zrle.decode(r, self.fb, x, y, w, h), 7: lambda: self.tight.decode(r, self.fb, x, y, w, h)}[enc]()
    def readCursor(self, r, hx, hy, w, h):
        maskRow = (w+7)//8
        if w == 0 or h == 0: self.cursor = None; return
        pix = r.bytes(w*h*4); mask = r.bytes(maskRow*h); out = [0]*(w*h)
        for yy in range(h):
            for xx in range(w):
                if (mask[yy*maskRow + (xx >> 3)] >> (7 - (xx & 7))) & 1:
                    o = (yy*w+xx)*4; out[yy*w+xx] = (pix[o] | pix[o+1] << 8 | pix[o+2] << 16) | 0xFF000000
        self.cursor = (w, h, hx, hy, sum(1 for v in out if v))
    def pump(self, seconds):
        import select
        end = time.time()+seconds
        while time.time() < end:
            if self.r.buf or select.select([self.s], [], [], 0.2)[0]:
                self.readMessage()
