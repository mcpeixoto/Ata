// node render.mjs <reel> [t t t]  -> frames piped to ffmpeg, or stills at the given seconds
import {createRequire} from 'module';import {spawn} from 'child_process';import {mkdirSync} from 'fs';import {homedir} from 'os';import {globSync} from 'fs';
const {chromium}=createRequire(homedir()+'/Documents/Coding/VozHospital/')('playwright-core');
const [,,r,...ts]=process.argv,FPS=30,here=import.meta.dirname,tmp=process.env.TMP_OUT||'/tmp';
const exe=globSync(homedir()+'/Library/Caches/ms-playwright/chromium_headless_shell-*/*/chrome-headless-shell').sort().at(-1);
const b=await chromium.launch({executablePath:exe});
const open=async()=>{const p=await b.newPage({viewport:{width:1080,height:1920}});await p.goto(`file://${here}/reels.html?r=${r}`);await p.evaluate(()=>document.fonts.ready);return p};
if(ts.length){const p=await open();for(const t of ts){await p.evaluate(t=>go(t),+t);await p.screenshot({path:`${tmp}/${r}-${t}.png`})}await b.close();process.exit()}
const ps=await Promise.all([0,1,2,3].map(open)),n=Math.round(await ps[0].evaluate(()=>D)*FPS);
const ff=spawn('ffmpeg',['-y','-loglevel','error','-f','image2pipe','-framerate',FPS,'-c:v','mjpeg','-i','-','-i',`${tmp}/${r}.wav`,'-c:v','libx264','-pix_fmt','yuv420p','-vf','scale=out_color_matrix=bt709:out_range=tv','-colorspace','bt709','-color_primaries','bt709','-color_trc','bt709','-crf','17','-preset','medium','-c:a','aac','-b:a','160k','-ar','44100','-shortest','-movflags','+faststart',`${here}/reel-${r}.mp4`],{stdio:['pipe','inherit','inherit']});
for(let i=0;i<n;i+=4){const f=await Promise.all(ps.map(async(p,k)=>{if(i+k>=n)return;await p.evaluate(t=>go(t),(i+k)/FPS);return p.screenshot({type:'jpeg',quality:96})}));for(const x of f)if(x&&!ff.stdin.write(x))await new Promise(s=>ff.stdin.once('drain',s))}
ff.stdin.end();await new Promise(s=>ff.on('close',s));await b.close();
