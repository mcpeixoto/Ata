"""Renders the still posts of batch 3 with batch 1's look."""
import importlib.util, os, subprocess, sys, tempfile, glob
HERE=os.path.dirname(os.path.abspath(__file__))
full=open(f"{HERE}/../2026-12-lote-1/build.py").read()
src=(full.split("P = {")[0]+"def render"+full.split("def render")[1].split("with ThreadPoolExecutor")[0]).replace("os.path.abspath(__file__)",repr(f"{HERE}/images.py"))
exec(src)
X="""<style>.t p{font-size:44px;line-height:1.34;font-weight:600;margin-bottom:34px}.t b{color:#8338E0;display:block}.t p:last-child{margin:0}.q{font-size:56px;line-height:1.25;font-weight:700;padding:34px 0;border-bottom:3px solid #35313D}.q:last-child{border:0}</style>"""
P={
"ag1":page("<div class=mid><h1 class=xl>Steal this <em>four‑line</em> agenda.</h1><p class=l>Paste it into the invite. If you can't fill it in, you may not need the meeting.</p></div><p class=f>Swipe</p>","1/3"),
"ag2":page(X+"<h1 style='font-size:84px'>Copy this.</h1><div class='card t' style='margin:auto 0'><p><b>We're here to decide</b>Launch on Friday, or wait a week?</p><p><b>Read before</b>The test results, 2 pages.</p><p><b>Who needs to be there</b>Rita, Sam, Alex. Everyone else gets the notes.</p><p><b>We end when</b>There's a date and a name next to it.</p></div>","2/3"),
"ag3":page("<div class=mid><h1>Then let someone else <em>take the notes.</em></h1><p class=l>Ata records the meeting and writes down who said what, on iPhone and Mac. Tell people before you record.</p></div><p class=f>Save this for your next invite</p>","3/3",True),
"students":page(X+"<h1 style='font-size:112px;margin-top:50px'>Listen <em>or</em> write everything down?</h1><p class=l>In a lecture, doing both at once is hard. Put the iPhone on the desk and listen.</p><div class=card>"+"".join(f"<div class=row><time>{t}</time><div>{x}</div></div>" for t,x in [("12:04","So why does the price fall when supply goes up?"),("12:11","Draw the two curves. Look where they cross."),("12:38","This one comes up in the exam every year.")])+"</div><p class=f>Ask your teacher first. Example lecture.</p>"),
}
with ThreadPoolExecutor(4) as ex: list(ex.map(render,P))
