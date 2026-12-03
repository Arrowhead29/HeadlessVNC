# Protocol tests

`mirror_client.py` is a line-by-line Python port of the Swift RFB core (`Headless/RFB`).
`run_tests.py` connects it to a real TigerVNC server and checks every decoded frame
pixel-for-pixel against an X11 screenshot.

```bash
# Ubuntu: apt install tigervnc-standalone-server tigervnc-tools imagemagick xdotool xterm
#         pip install pillow pycryptodome
echo "testpass" | vncpasswd -f > passwd
Xvnc :1 -geometry 1280x800 -depth 24 -rfbport 5901 -SecurityTypes VncAuth -PasswordFile passwd &
export DISPLAY=:1
xsetroot -solid "#335577"; xdotool mousemove 1265 785
display -geometry +40+30 photo.png & display -geometry +680+200 ui.png &
python3 run_tests.py        # Raw, RRE, Hextile, ZRLE, Tight, Tight+JPEG
python3 des_check.py ../../Headless/RFB/DES.swift
```
