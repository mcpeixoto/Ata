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
def track(name,d,cues,big,bpm=104):
    x=np.zeros(int(d*SR)); b=60/bpm; n=int(d/b)+1
    for k in range(n):
        c=CH[(k//4)%4]; quiet=k*b<big
        if not quiet or k%2==0: add(x,k*b,kick(.2 if quiet else .33))
        add(x,(k+.5)*b,hat())
        for j,o in enumerate((0,.5)): add(x,(k+o)*b,pluck(c[(k*2+j)%4]+12,g=.06 if quiet else .085))
        if k%4==0: add(x,k*b,pluck(c[0]-12,2.2,.17))
    for i,c in enumerate(cues): add(x,c,pop(i%6))
    t=np.arange(len(x))/SR; x*=np.minimum(1,(d-t)/.7).clip(0,1); x=np.tanh(x*1.5); x*=.72/np.abs(x).max()
    with wave.open(f"{OUT}/{name}.wav","wb") as w: w.setnchannels(1);w.setsampwidth(2);w.setframerate(SR);w.writeframes((x*32767).astype("<i2").tobytes())
track("voices",12.6,[3.1+i*.42 for i in range(5)]+[7.35,7.5,7.7,9.8],2.9)
track("friday",12.8,[1.1,2,3.1,4.2,4.7,5.2,8.7,10.3],7.0)
track("three",14.4,[2.9,3.8,5.8,6.7,8.7,9.6,11.6],2.9,96)
track("plane",12.4,[1.1,6.1,6.9,9.8],5.1)
