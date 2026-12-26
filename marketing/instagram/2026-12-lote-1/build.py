"""Renders the first Instagram batch: 1080x1350 JPEGs from HTML, headless Chromium."""
import glob, os, subprocess, tempfile
from concurrent.futures import ThreadPoolExecutor

HERE = os.path.dirname(os.path.abspath(__file__))
SHELL = sorted(glob.glob(os.path.expanduser(
    "~/Library/Caches/ms-playwright/chromium_headless_shell-*/*/chrome-headless-shell")))[-1]
CSS = """
*{box-sizing:border-box;margin:0}body{width:1080px;height:1350px;overflow:hidden;font-family:ui-rounded,'SF Pro Rounded',system-ui;
background:#F5F0FE;color:#16141C;padding:84px 80px;display:flex;flex-direction:column;-webkit-font-smoothing:antialiased}
body.d{background:#16141C;color:#fff}
.top{display:flex;align-items:center;gap:18px;font-size:36px;font-weight:700}.top img{width:76px;margin:-6px}
.top span{margin-left:auto;font-weight:500;font-size:30px;color:#6B6577}.d .top span{color:#A8A2B5}
h1{font-size:104px;line-height:1.02;letter-spacing:-3px;font-weight:800;margin-top:76px;text-wrap:balance}
h1.xl{font-size:132px}em{font-style:normal;color:#8338E0}.d em{color:#B98CFF}
p.l{font-size:42px;line-height:1.34;margin-top:36px;color:#4A4555;font-weight:500;text-wrap:pretty}.d p.l{color:#C9C4D4}
.mid{flex:1;display:flex;flex-direction:column;justify-content:center}
.card{background:#fff;border-radius:36px;padding:44px 46px;margin-top:auto;box-shadow:0 18px 50px #5a2ba01c}
.d .card{background:#29262F;box-shadow:none}
.row{display:grid;grid-template-columns:118px 1fr;font-size:36px;line-height:1.32;padding:17px 0}
.row time{font-family:ui-monospace,Menlo;font-size:28px;color:#8A8496;padding-top:5px}.row b{display:block;font-size:31px}
.a{color:#4A6FE8}.b{color:#0F9A6C}.c{color:#8338E0}.d .a{color:#8FA8FF}.d .b{color:#40D19E}
.hl{background:#EFE5FD;border-radius:22px;margin:0 -22px;padding:17px 22px}
.f{font-size:28px;color:#6B6577;margin-top:30px;font-weight:500;line-height:1.35}.d .f{color:#A8A2B5}
li{list-style:none;font-size:42px;line-height:1.28;padding:21px 0;display:flex;gap:26px;font-weight:600}
li i{font-style:normal;color:#8338E0;font-weight:800}.d li i{color:#B98CFF}
.big{font-size:330px;font-weight:800;letter-spacing:-14px;line-height:.9;color:#8338E0;margin-top:90px}
.rec{display:flex;align-items:center;gap:22px;font-size:34px;font-weight:700;color:#D11F45}.d .rec{color:#FF6B87}
.rec u{width:24px;height:24px;border-radius:50%;background:#F0365A}.rec s{margin-left:auto;text-decoration:none;font-size:66px;color:#16141C;font-variant-numeric:tabular-nums}.d .rec s{color:#fff}
.w{display:flex;align-items:center;gap:9px;height:130px;margin-top:26px}.w i{flex:1;border-radius:9px;background:#B98CFF}
.q{background:#8338E0;color:#fff;border-radius:34px 34px 8px 34px;padding:30px 38px;font-size:40px;line-height:1.3;font-weight:600;margin-left:110px}
.ph{flex:1;min-height:0;margin:56px auto -84px;width:700px;overflow:hidden;background:#fff;border-radius:60px 60px 0 0;border:12px solid #16141C;border-bottom:0}
.ph img{width:100%;display:block}.mac{width:590px;margin:auto;border-radius:25px;display:block}
.r{font-size:38px;line-height:1.4;margin-top:36px;font-weight:500}
"""
def page(body, right="", dark=False):
    return (f"<!doctype html><html lang=en><meta charset=utf-8><style>{CSS}</style><body class='{'d' if dark else ''}'>"
            f"<div class=top><img src='file://{HERE}/icon.png'>Ata<span>{right}</span></div>{body}</body></html>")
def row(t, cls, who, text, hl=False):
    return f"<div class='row{' hl' if hl else ''}'><time>{t}</time><div><b class={cls}>{who}</b>{text}</div></div>"
WAVE = "<div class=w>" + "".join(f"<i style='height:{h}%'></i>" for h in
    [18,34,62,40,78,55,92,66,38,24,48,84,100,70,44,58,30,20,42,74,88,52,36,64,46,26,16,32,54,28]) + "</div>"
def phone(img, top=0):
    return f"<div class=ph><img src='file://{HERE}/{img}' style='margin-top:{top}px'></div>"
P = {
"1a": page("<div class=mid><h1 class=xl>The meeting's over. Who said they'd do <em>what?</em></h1></div><p class=f>Swipe</p>", "1/4"),
"1b": page("<h1>See who said what.</h1>" + phone("app-transcript.png", -178), "2/4"),
"1c": page("<h1>Get the key points.</h1><p class=l>Summaries need a device with Apple Intelligence.</p>" + phone("app-notes.png", -178), "3/4"),
"1d": page("<div class=mid><h1>You talk.<br>Ata writes it up.</h1><p class=l>For iPhone and Mac. 300 free minutes a month on each, no account needed.</p></div>"
    "<p class=f>iPhone with iOS 26. Apple Silicon Mac with macOS 14.2 or later.<br>Link in bio.</p>", "4/4", True),
"2": page("<h1>No bot joins your call.</h1><p class=l>It records your mic and your Mac's own audio.</p>"
    f"<img class=mac src='file://{HERE}/mac-card.png'><p class=f>Zoom, Teams, Meet and others. Always ask before you record.</p>", "Mac", True),
"3": page("<h1>You already own the recorder.</h1><p class=l>Tap record, lock the screen, put your iPhone on the table.</p>" + phone("app-record.png", -60), "iPhone"),
"4": page("<h1>Ask Claude what was said.</h1><div class=card style='margin-top:70px'><div class=q>What did Rita say she'd finish?</div>"
    "<div class=r>In Tuesday's call, at <b>00:07</b>, Rita said the design is done and she can finish the onboarding copy by Wednesday.</div></div>"
    "<p class=f style='margin-top:auto'>Example with a made-up meeting. Connect it in Settings on Ata for Mac.</p>", "Mac"),
"5": page("<div class=big>300</div><h1 style='margin-top:40px'>free minutes a month.</h1><p class=l>That's five hours of meetings, every month. iPhone and Mac are counted separately.</p>"
    "<p class=f style='margin-top:auto'>Need more? Ata Pro is $6.99 a month or $44.99 a year in the US.</p>", "Free"),
"6": page("<h1>Before you hit record, say this.</h1><div class=card style='margin:auto 0'><p style='font-size:58px;line-height:1.28;font-weight:700'>“Mind if I record this for my notes? I won't share the audio with anyone.”</p></div>"
    "<p class=l style='margin-top:0'>It takes ten seconds. If anyone says no, don't record.</p>", "Good habit", True),
}
def render(k):
    d = tempfile.mkdtemp(); h, png = f"{d}/p.html", f"{d}/p.png"
    open(h, "w").write(P[k])
    subprocess.run([SHELL, "--hide-scrollbars", "--allow-file-access-from-files", "--window-size=1080,1350", f"--screenshot={png}", f"file://{h}"], check=True, capture_output=True, timeout=50)
    subprocess.run(["magick", png, "-quality", "93", f"{HERE}/ata-{k}.jpg"], check=True)
with ThreadPoolExecutor(4) as ex: list(ex.map(render, P))
