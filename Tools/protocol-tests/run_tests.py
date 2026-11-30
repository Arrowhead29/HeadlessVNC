import subprocess, os, time, math, sys
from PIL import Image, ImageChops
from mirror_client import Client
os.environ['DISPLAY'] = ':1'
def screenshot():
    subprocess.run("xwd -root -silent | convert xwd:- /tmp/shot.png", shell=True, check=True)
    return Image.open('/tmp/shot.png').convert('RGB')
def compare(a, b):
    from PIL import ImageDraw
    a = a.copy(); b = b.copy()
    for im in (a, b): ImageDraw.Draw(im).rectangle([1230, 750, 1279, 799], fill=(0, 0, 0))  # pointer parked here
    diff = ImageChops.difference(a, b); bbox = diff.getbbox()
    if not bbox: return 0, None, float('inf')
    px = list(diff.get_flattened_data()) if hasattr(diff,"get_flattened_data") else list(diff.getdata()); n = sum(1 for p in px if p != (0,0,0))
    mse = sum(c*c for p in px for c in p) / (len(px)*3)
    return n, bbox, 10*math.log10(255*255/mse)
CL = lambda l: -256+l; JQ = lambda q: -32+q
cases = [
  ("Raw",        [0, -239, -223, -224]),
  ("RRE",        [2, -239, -223, -224]),
  ("Hextile",    [5, -239, -223, -224]),
  ("ZRLE",       [16, -239, -223, -224, CL(6)]),
  ("Tight",      [7, -239, -223, -224, CL(6)]),
  ("Tight+JPEG", [7, -239, -223, -224, CL(6), JQ(7)]),
]
ok = True
for name, encs in cases:
    c = Client('127.0.0.1', 5901, 'testpass', encs)
    dn, w, h = c.handshake()
    c.pump(2.5)
    ref = screenshot()
    n, bbox, psnr = compare(c.fb.image(), ref)
    lossy = 'JPEG' in name
    good = (n == 0) if not lossy else psnr > 30
    # Change the screen to force incremental updates through the same zlib streams
    for step in range(3):
        img = 'ui2.png' if (step % 2 == 0) else 'ui.png'
        pr = subprocess.Popen(['display', '-geometry', '+680+200', img], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        time.sleep(0.8); c.pump(1.2)
        subprocess.run("xdotool search --class display windowmove %d %d 2>/dev/null" % (60+step*40, 420+step*10), shell=True)  # move windows (CopyRect if enabled)
        time.sleep(0.5); c.pump(1.2)
        pr.terminate(); time.sleep(0.5); c.pump(1.2)
    ref2 = screenshot()
    n2, bbox2, psnr2 = compare(c.fb.image(), ref2)
    good2 = (n2 == 0) if not lossy else psnr2 > 30
    ok &= good and good2
    print(f"{name:11s} first: {'PASS' if good else 'FAIL'} diff_px={n} psnr={psnr:.1f} | after updates: {'PASS' if good2 else 'FAIL'} diff_px={n2} psnr={psnr2:.1f} bbox={bbox2}")
    print(f"            encodings seen={c.encCount} tight={c.tight.stats} cursor={c.cursor}")
    c.s.close()
    # restore original layout for next case
    subprocess.run("pkill -f 'display -geometry'", shell=True); time.sleep(0.3)
    subprocess.Popen(['display','-geometry','+40+30','photo.png'], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    subprocess.Popen(['display','-geometry','+680+200','ui.png'], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    time.sleep(1.5)
print("ALL PASS" if ok else "SOME FAILED")
