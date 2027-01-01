{// the guided film: it plays by itself, says one thing at a time, and starts again
const $=i=>document.getElementById(i),still=matchMedia('(prefers-reduced-motion:reduce)').matches,film=$('film'),tall=matchMedia('(max-aspect-ratio:4/5)');
const LINES=[[0,'A live looper you play with your feet'],[6,'Press a pedal to record'],[8.58,'Then add the next part'],[13.75,'A light above every pedal'],[16.75,'One knob for levels and effects'],[19.75,'Now the back'],[23.3,'Power over USB-C'],[25,'MIDI in and out'],[26.55,'Two jacks for more pedals'],[28,'USB for your audio interface'],[31.2,'All of it is open source']];
LINES.slice(1).forEach(([,t])=>{const l=document.createElement('h2');l.textContent=t;$('lines').append(l)});
const lines=[...$('lines').children];
const pick=()=>{const at=film.currentTime||0;film.src=tall.matches?'media/tour-tall.mp4?v=127a070d':sharp?'media/tour-wide-4k.mp4?v=77c03b4b':'media/tour-wide.mp4?v=b7501eb6';if(at)film.addEventListener('loadedmetadata',()=>{film.currentTime=at},{once:true});if(!held&&seen)play()};
// a browser that refuses to start it (a phone saving power) gets the play button
const play=()=>film.play().catch(e=>{if(e.name==='NotAllowedError')hold(true)});
let held=still,seen=true;const hold=v=>{held=v;$('hold').classList.toggle('held',v);$('hold').setAttribute('aria-label',v?'Play the film':'Pause the film');v?film.pause():play()};
// from here only play() starts it: a new source must not undo the visitor's pause
film.autoplay=false;$('hold').hidden=false;if(still)hold(true)
// a large, sharp screen gets the 4K films and the large Dash, when the pictures came at 2 MB a second or more
let sharp=false;const quick=()=>{const got=performance.getEntriesByType('resource').filter(e=>e.initiatorType==='img'&&e.transferSize>1e4),size=got.reduce((a,e)=>a+e.transferSize,0);
  return !navigator.connection?.saveData&&(!got.length||size/(Math.max(...got.map(e=>e.responseEnd))-Math.min(...got.map(e=>e.requestStart)))>2000)}; // bytes a millisecond; none: they were in the browser's cache
// every picture of the page first, then Dash and the film: nobody scrolls to an empty part
let hop='',there=false,danced;const dance=new Promise(r=>danced=r),get=u=>fetch(u).then(r=>r.ok?r.blob():Promise.reject()).then(b=>URL.createObjectURL(b));const dash=$('dash');const pictures=[...document.images].map(i=>i.decode().catch(()=>{}));
Promise.race([Promise.all(pictures),new Promise(r=>setTimeout(r,4000))]).then(()=>{sharp=!tall.matches&&innerWidth>=1000&&innerWidth*devicePixelRatio>2200&&quick();pick();tall.addEventListener('change',pick);
  if(sharp){const big=new Image();big.src='img/hear-2x.jpg?v=21862898';big.decode().then(()=>{song.poster=big.src}).catch(()=>{});if(still)dash.src='img/dash-still-2x.webp?v=7c2b7f20'}
  film.addEventListener('canplaythrough',more,{once:true});setTimeout(more,8000);
  if(!still)get(sharp?'img/dash-2x.webp?v=ba601a4e':'img/dash.webp?v=7680f23d').then(u=>{if(!there){hop=u;dash.style.visibility='hidden'}}).catch(()=>{})});
// then Dash's dance, the song and the pedal sounds, so that a press starts them at once
let asked=false,after=false;const more=()=>{if(!after&&!still)get(sharp?'img/dash-dance-2x.webp?v=8b2ddb34':'img/dash-dance.webp?v=cce34784').then(danced).catch(()=>{});after=true;if(asked)return;asked=true;tune();song.preload='auto';Object.values(pedals).concat($('loop')).forEach(b=>sound(b.dataset.fx||'plain'))};
$('hold').onclick=()=>hold(!held);
new IntersectionObserver(e=>{seen=e[0].isIntersecting;if(!held&&film.src)seen?play():film.pause()},{threshold:.15}).observe($('top'));
// Safari stops the film while the page is covered
document.addEventListener('visibilitychange',()=>{if(!document.hidden&&!held&&seen&&film.src)play()});
let was=-1;(function tick(){requestAnimationFrame(tick);if(!seen)return;const t=film.currentTime;let k=0;while(k+1<LINES.length&&LINES[k+1][0]<=t)k++;
  if(k!==was){was=k;lines.forEach((l,i)=>{l.classList.toggle('on',i===k);l.setAttribute('aria-hidden',i!==k)})}
})();
// the part with sound: the visitor starts it, and the console, its lights and its screens follow the music
const song=$('song'),loops=[...$('steps').children],listen=$('listenTo');
const SAID=[[0,'Hear four loops become a song'],[.35,'Record a guitar'],[5.2,'Add congas on top'],[9.8,'Add a shaker'],[14.63,'Add a bass'],[19.4,'Four loops, one song'],[21.97,'Mute the congas'],[24.37,'And bring them back'],[31.58,'Stop']],START=[.4,5.2,9.8,14.63],DONE=[5.2,9.8,14.63,19.4];
SAID.slice(1).forEach(([,t])=>{const l=document.createElement('h2');l.textContent=t;$('said').append(l)});const said=[...$('said').children];
const tune=()=>{song.src=sharp?'media/hear-4k.mp4?v=9d5cd844':'media/hear.mp4?v=d7e81ad1'};
const show=()=>{const t=song.currentTime,on=!song.paused&&!song.ended;$('listen').classList.toggle('on',on);listen.setAttribute('aria-label',on?'Pause the song':'Play the song, with sound');
  let k=0;if(t>0)while(k+1<SAID.length&&SAID[k+1][0]<=t)k++;said.forEach((l,i)=>{l.classList.toggle('on',i===k);l.setAttribute('aria-hidden',i!==k)});
  loops.forEach((e,i)=>{e.className=t<START[i]||t<=0||t>31.6?'':t<DONE[i]?'rec':i===1&&t>21.97&&t<24.37?'mute':'play';e.style.setProperty('--p',Math.max(0,Math.min(1,(t-START[i])/(DONE[i]-START[i]))))});if(on)requestAnimationFrame(show)};
listen.onclick=()=>{if(!song.paused)return song.pause();if(!song.src){asked=true;tune()}quiet();song.play().catch(()=>{})};
song.onplay=show;song.onpause=show;song.onseeked=show;song.onended=()=>{song.currentTime=0};
new IntersectionObserver(e=>{if(!e[0].isIntersecting)song.pause()},{threshold:.3}).observe($('listen'));
// the pedals: five versions of one loop run together and only one is heard, so a press changes the sound at once
const FILES={plain:'media/fx-plain.mp3?v=c2fcb1bf',drive:'media/fx-drive.mp3?v=96007e0d',echo:'media/fx-echo.mp3?v=1263c355',octaver:'media/fx-octaver.mp3?v=025f8aa4',tremolo:'media/fx-tremolo.mp3?v=b8937b5d'},files={},pedals=Object.fromEntries([...document.querySelectorAll('#board button')].map(b=>[b.dataset.fx,b])),sound=n=>files[n]??=fetch(FILES[n]).then(r=>r.ok?r.arrayBuffer():Promise.reject()).catch(()=>{delete files[n]});
let ctx,gains={},sources=[],heard='plain',going=false,turn=0;
const mark=()=>{Object.entries(pedals).forEach(([n,b])=>b.setAttribute('aria-pressed',going&&n===heard));$('effects').classList.toggle('on',going);$('loop').lastElementChild.textContent=going?'Stop':'Play the loop'};
const quiet=()=>{turn++;going=false;heard='plain';sources.forEach(s=>s.stop());sources=[];mark()};
const start=async n=>{song.pause();ctx??=new AudioContext();ctx.resume();heard=n;if(going){mix();return mark()}going=true;mark();const mine=++turn;
  const all=['plain',...Object.keys(pedals)],bytes=await Promise.all(all.map(sound));if(mine!==turn)return;if(bytes.some(b=>!b))return quiet();
  const ready=await Promise.all(bytes.map(b=>ctx.decodeAudioData(b.slice(0))));if(mine!==turn)return;const at=ctx.currentTime+.05;
  sources=ready.map((b,i)=>{const s=ctx.createBufferSource(),g=ctx.createGain();s.buffer=b;s.loop=true;s.loopStart=4.8;s.loopEnd=9.6;g.gain.value=all[i]===heard?1:0;gains[all[i]]=g;s.connect(g).connect(ctx.destination);s.start(at,4.8);return s})};
const mix=()=>Object.entries(gains).forEach(([n,g])=>g.gain.setTargetAtTime(n===heard?1:0,ctx.currentTime,.02));
Object.entries(pedals).forEach(([n,b])=>b.onclick=()=>start(going&&heard===n?'plain':n));$('loop').onclick=()=>going?quiet():start('plain');
new IntersectionObserver(e=>{if(!e[0].isIntersecting&&going)quiet()},{threshold:.3}).observe($('effects'));
document.addEventListener('visibilitychange',()=>{if(document.hidden){song.pause();if(going)quiet()}});
// the words of a part come in when the visitor arrives, every time; its pictures are always there
if(!still)document.querySelectorAll('main>section:not(.tour,.hear)').forEach(part=>{
  part.querySelectorAll('h2').forEach(h=>{h.innerHTML=h.textContent.split(' ').map(w=>`<span class="a">${w}</span>`).join(' ')});
  const items=part.querySelectorAll('h2 .a,.lead p,li,.cap,.flutter p,.flutter div img,.by p,.btn');
  items.forEach((e,i)=>{e.classList.add('a');e.style.setProperty('--d',i*70+'ms')});
  part.querySelectorAll('.two,.devices,.map,.board').forEach(e=>e.classList.add('pic'));
  new IntersectionObserver(es=>{const e=es.at(-1),r=e.intersectionRatio;if(r>=.4||e.intersectionRect.height>=innerHeight*.4)part.classList.add('in');else if(!r)part.classList.remove('in')},{threshold:[0,.05,.1,.2,.3,.4]}).observe(part)});
// Dash hops in when the visitor gets there, waves, and dances for as long as they stay
const HOP=3334; // milliseconds
const move=()=>dance.then(u=>{dash.src=u}); // the still picture is the dance's first, and the hop ends on it
new IntersectionObserver((es,o)=>{if(!es[0].isIntersecting)return;o.disconnect();there=true;if(!hop)return move();
  dash.onload=()=>{dash.onload=null;dash.style.visibility='';setTimeout(move,HOP)};dash.src=hop},{threshold:.3}).observe(dash);
// one swipe or push of the wheel moves one part; touch and keys use the browser's own snapping
const parts=[...document.querySelectorAll('main>section')],low=matchMedia('(max-height:620px)');
const here=()=>parts.reduce((a,p,i)=>Math.abs(p.getBoundingClientRect().top)<Math.abs(parts[a].getBoundingClientRect().top)?i:a,0);
let last=0,moved=0,goal=0,way=0,sum=0,used=false,recent=[],peak=0,floor=Infinity;
addEventListener('wheel',e=>{if(e.ctrlKey||low.matches||Math.abs(e.deltaX)>Math.abs(e.deltaY))return;e.preventDefault();if(!e.deltaY)return;
  const now=e.timeStamp,y=e.deltaY*(e.deltaMode===1?18:e.deltaMode===2?innerHeight:1),gap=now-last;
  if(gap<150&&Math.sign(y)===-way&&Math.abs(y)<4)return; // fingers roll back a little as they leave
  const pause=gap>400||gap>150&&Math.abs(y)>=recent.at(-1)*.9||Math.sign(y)!==way;last=now;way=Math.sign(y);
  if(pause)recent=[];recent=[...recent.slice(-2),Math.abs(y)];const push=recent.reduce((a,b)=>a+b)/recent.length,moving=now-moved<600;
  // a trackpad glides on for a second after the fingers leave: speed that grows again is the next swipe
  // while the page is still on its way, an uneven swipe is still the same swipe
  if(moving)peak=floor=push;else if(push<peak*.8)floor=Math.min(floor,push);const again=!moving&&push>floor*2+8;
  const spin=now-moved>800&&push>=50&&push>=peak*.9; // a wheel that keeps turning
  if(pause||again||spin){used=false;sum=0;peak=0;floor=Infinity}
  if(push>peak)peak=push;
  if(used||moving)return;sum+=y;if(Math.abs(sum)<40)return;
  goal=Math.max(0,Math.min(parts.length-1,(now-moved<700?goal:here())+way));used=true;moved=now;parts[goal].scrollIntoView()},{passive:false});
}
