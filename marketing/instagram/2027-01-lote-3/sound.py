"""Writes the reels' soundtracks. Everything is synthesised here: no samples, no licences."""
import numpy as np, wave, os
SR=44100; OUT=os.environ.get("TMP_OUT","/tmp")
hz=lambda m:440*2**((m-69)/12)
def add(x,t,s):
    i=int(t*SR); s=s[:max(0,len(x)-i)]; x[i:i+len(s)]+=s
def pluck(m,d=.9,g=.1):
    t=np.arange(int(d*SR))/SR; f=hz(m)
    return g*(np.sin(2*np.pi*f*t)+.35*np.sin(4*np.pi*f*t)*np.exp(-6*t)+.12*np.sin(6*np.pi*f*t)*np.exp(-12*t))*np.exp(-4.2*t)*np.minimum(1,t/.004)
def kick(g=.33):
    t=np.arange(int(.28*SR))/SR; return g*np.sin(2*np.pi*(48*t+9*(1-np.exp(-26*t))))*np.exp(-13*t)
def hat(g=.028):
    t=np.arange(int(.05*SR))/SR; n=np.random.default_rng(3).normal(size=len(t)); return g*np.diff(n,prepend=0)*np.exp(-75*t)
def pop(up=0,g=.2):
    t=np.arange(int(.14*SR))/SR; f=520+up*70; return g*np.sin(2*np.pi*(f*t+900*t*t))*np.exp(-30*t)*np.minimum(1,t/.002)
CH=[[57,64,69,72],[53,60,65,69],[48,60,64,67],[55,62,67,71]]
def track(name,d,cues,big,bpm=104,soft=False):
    x=np.zeros(int(d*SR)); b=60/bpm; n=int(d/b)+1
    for k in range(n):
        c=CH[(k//4)%4]; quiet=k*b<big
        if not soft and (not quiet or k%2==0): add(x,k*b,kick(.2 if quiet else .33))
        soft or add(x,(k+.5)*b,hat())
        for j,o in enumerate((0,.5)): add(x,(k+o)*b,pluck(c[(k*2+j)%4]+12,g=.06 if quiet else .085))
        if k%4==0: add(x,k*b,pluck(c[0]-12,2.2,.17))
    for i,c in enumerate(cues): add(x,c,pop(i%6))
    t=np.arange(len(x))/SR; x*=np.minimum(1,(d-t)/.7).clip(0,1); x=np.tanh(x*1.5); x*=.72/np.abs(x).max()
    with wave.open(f"{OUT}/{name}.wav","wb") as w: w.setnchannels(1);w.setsampwidth(2);w.setframerate(SR);w.writeframes((x*32767).astype("<i2").tobytes())
track("stories",14.6,[3.3,5.6,7.9,10.2,12.65],99,76,True)
track("recipe",14.2,[1,1.9,3.3,4.2,5.5,6.5,9.1,12.25],9,92)
track("cost",14.6,[.9+i*.28 for i in range(8)]+[6.1,9.1,12.65],6)
track("translate",15.2,[1.4+i*2.7 for i in range(4)]+[12.2,13.65],2.9,100)
track("bots",13.8,[1.6,2.5,3.3,4,7.1,11.65],7)
track("lock",13.2,[1.2,2.7,5.6,10.65],2.6)
