import re, sys, os
src = open(sys.argv[1]).read()
def table(name):
    m = re.search(r'static let %s: \[[A-Za-z0-9\[\]]+\] = \[(.*?)\n    \]' % name, src, re.S)
    body = m.group(1)
    return [int(x) for x in re.findall(r'\d+', body)]
IP,FP,E,P,PC1,PC2 = (table(n) for n in ["IP","FP","E","P","PC1","PC2"])
SH=[int(x) for x in re.findall(r'\d+', re.search(r'SHIFTS: \[Int\] = \[(.*?)\]', src).group(1))]
S = table("SBOX"); SBOX=[S[i*64:(i+1)*64] for i in range(8)]
assert len(IP)==64 and len(FP)==64 and len(E)==48 and len(P)==32 and len(PC1)==56 and len(PC2)==48 and len(SH)==16 and len(S)==512
def permute(v, t, bits):
    o=0
    for p in t: o=(o<<1)|((v>>(bits-p))&1)
    return o
def ks(key):
    pc1=permute(key,PC1,64); c=(pc1>>28)&0xFFFFFFF; d=pc1&0xFFFFFFF; out=[]
    for s in SH:
        c=((c<<s)|(c>>(28-s)))&0xFFFFFFF; d=((d<<s)|(d>>(28-s)))&0xFFFFFFF
        out.append(permute((c<<28)|d,PC2,56))
    return out
def enc(block,key):
    ip=permute(block,IP,64); l=ip>>32; r=ip&0xFFFFFFFF
    for k in ks(key):
        e=permute(r,E,32)^k; so=0
        for i in range(8):
            six=(e>>(42-6*i))&0x3F; row=((six&0x20)>>4)|(six&1); col=(six>>1)&0xF
            so=(so<<4)|SBOX[i][row*16+col]
        f=permute(so,P,32); l,r=r,l^f
    return permute((r<<32)|l,FP,64)
assert enc(0x0123456789ABCDEF,0x133457799BBCDFF1)==0x85E813540F0AB405, hex(enc(0x0123456789ABCDEF,0x133457799BBCDFF1))
from Crypto.Cipher import DES as CDES
for _ in range(200):
    k=os.urandom(8); b=os.urandom(8)
    assert enc(int.from_bytes(b,'big'),int.from_bytes(k,'big'))==int.from_bytes(CDES.new(k,CDES.MODE_ECB).encrypt(b),'big')
print("DES tables + algorithm OK")
