"""Renders the still posts of batch 2 with batch 1's look."""
import importlib.util, os, subprocess, sys, tempfile, glob
HERE=os.path.dirname(os.path.abspath(__file__))
full=open(f"{HERE}/../2026-12-lote-1/build.py").read()
src=(full.split("P = {")[0]+"def render"+full.split("def render")[1].split("with ThreadPoolExecutor")[0]).replace("os.path.abspath(__file__)",repr(f"{HERE}/images.py"))
exec(src)
X="""<style>.g{display:grid;grid-template-columns:repeat(4,1fr);gap:16px;margin-top:44px;flex:1}.g div{background:#fff;border-radius:26px;display:flex;align-items:center;justify-content:center;text-align:center;font-size:33px;line-height:1.16;font-weight:700;padding:14px;text-wrap:balance}
.g .o{background:#8338E0;color:#fff}.t p{font-size:46px;line-height:1.36;font-weight:600;margin-bottom:30px}.t b{color:#8338E0}.t p:last-child{margin:0}</style>"""
CELLS=["You're on mute","Can everyone see my screen?","Sorry, go ahead","No, you go","Let's take this offline","A dog has opinions","Quick one","It is not a quick one","Let's circle back","Who's taking notes?","I'll send that after","They never send that after","We're at time","One last thing","Could have been an email","Happy new year, by the way"]
P={
"bingo":page(X+"<h1 style='font-size:92px;margin-top:50px'>Meeting bingo, <em>January edition</em></h1><div class=g>"+"".join(f"<div{' class=o' if c=='Who' +chr(39)+'s taking notes?' else ''}>{c}</div>" for c in CELLS)+"</div><p class=f>Four in a row and you may leave early.</p>"),
"fu1":page("<div class=mid><h1 class=xl>Steal this <em>follow-up</em> message.</h1><p class=l>Five lines. Send it before you forget the meeting.</p></div><p class=f>Swipe</p>","1/4"),
"fu2":page(X+"<h1 style='font-size:84px'>Copy this.</h1><div class='card t' style='margin:auto 0'><p>Hi all,</p><p><b>We decided:</b> launch on Friday.</p><p><b>Who does what:</b> Rita, onboarding copy, by Wednesday.</p><p><b>Still open:</b> do we keep the old pricing page?</p><p>If I got something wrong, tell me by tomorrow.</p></div>","2/4"),
"fu3":page("<div class=mid><h1>The last line does the work.</h1><p class=l>“If I got something wrong, tell me by tomorrow.” It gives people a clear moment to correct you, instead of three weeks later.</p></div>","3/4",True),
"fu4":page("<h1>Or start from a draft.</h1><p class=l>With a summary in Ata, tap Copy follow-up draft and paste it into your email. Read it before you send it.</p><div class=ph><img src='file://"+HERE+"/../2026-12-lote-1/app-notes.png' style='margin-top:-178px'></div>","4/4"),
}
with ThreadPoolExecutor(5) as ex: list(ex.map(render,P))
