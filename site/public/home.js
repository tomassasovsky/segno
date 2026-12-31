{// the guided film: it plays by itself, says one thing at a time, and starts again
const $=i=>document.getElementById(i),still=matchMedia('(prefers-reduced-motion:reduce)').matches,film=$('film'),tall=matchMedia('(max-aspect-ratio:4/5)');
const LINES=[[0,'A live looper you play with your feet'],[6,'Press a pedal to record'],[8.58,'Then add the next part'],[13.75,'A light above every pedal'],[16.75,'One knob for levels and effects'],[19.75,'Now the back'],[23.3,'Power over USB-C'],[25,'MIDI in and out'],[26.55,'Two jacks for more pedals'],[28,'USB for your audio interface'],[31.2,'All of it is open source']];
LINES.slice(1).forEach(([,t])=>{const l=document.createElement('h2');l.textContent=t;$('lines').append(l)});
const lines=[...$('lines').children];
const pick=()=>{const at=film.currentTime||0;film.src=tall.matches?'/media/tour-tall.mp4?v=127a070d':'/media/tour-wide.mp4?v=b7501eb6';if(at)film.addEventListener('loadedmetadata',()=>{film.currentTime=at},{once:true});if(!held&&seen)play()};
// a browser that refuses to start it (a phone saving power) gets the play button
const play=()=>film.play().catch(e=>{if(e.name==='NotAllowedError')hold(true)});
let held=still,seen=true;const hold=v=>{held=v;$('hold').classList.toggle('held',v);$('hold').setAttribute('aria-label',v?'Play the film':'Pause the film');v?film.pause():play()};
// from here only play() starts it: a new source must not undo the visitor's pause
film.autoplay=false;$('hold').hidden=false;if(still)hold(true)
// every picture of the page first, then Dash and the film: nobody scrolls to an empty part
let hop='',there=false;const dash=$('dash');const pictures=[...document.images].map(i=>i.decode().catch(()=>{}));
Promise.race([Promise.all(pictures),new Promise(r=>setTimeout(r,4000))]).then(()=>{pick();tall.addEventListener('change',pick);
  if(!still)fetch('/img/dash.webp?v=98048304').then(r=>r.ok?r.blob():null).then(b=>{if(b&&!there){hop=URL.createObjectURL(b);dash.style.visibility='hidden'}}).catch(()=>{})});
$('hold').onclick=()=>hold(!held);
new IntersectionObserver(e=>{seen=e[0].isIntersecting;if(!held&&film.src)seen?play():film.pause()},{threshold:.15}).observe($('top'));
// Safari stops the film while the page is covered
document.addEventListener('visibilitychange',()=>{if(!document.hidden&&!held&&seen&&film.src)play()});
let was=-1;(function tick(){requestAnimationFrame(tick);if(!seen)return;const t=film.currentTime;let k=0;while(k+1<LINES.length&&LINES[k+1][0]<=t)k++;
  if(k!==was){was=k;lines.forEach((l,i)=>{l.classList.toggle('on',i===k);l.setAttribute('aria-hidden',i!==k)})}
})();
// the sections below arrive once, on their own
const io=new IntersectionObserver(es=>es.forEach(e=>{if(e.isIntersecting){e.target.classList.add('in');io.unobserve(e.target)}}),{threshold:0});
document.querySelectorAll('.rear h2,.two,.app h2,.devices,.lead,.map,.flutter>div').forEach(e=>{e.classList.add('show');io.observe(e)});
// Dash hops in when the visitor gets there, waves and stays; the still picture stands there if the hop is not loaded yet
new IntersectionObserver((es,o)=>{if(!es[0].isIntersecting)return;o.disconnect();there=true;if(!hop)return;dash.onload=()=>{dash.style.visibility=''};dash.src=hop},{threshold:.3}).observe(dash);
// one push of the wheel or trackpad moves one part; touch and keys use the browser's own snapping
const parts=[...document.querySelectorAll('main>section')],low=matchMedia('(max-height:620px)');let last=0,before=0,sum=0,used=false,rest=0;
const here=()=>parts.reduce((a,p,i)=>Math.abs(p.getBoundingClientRect().top)<Math.abs(parts[a].getBoundingClientRect().top)?i:a,0);
addEventListener('wheel',e=>{if(e.ctrlKey||low.matches||Math.abs(e.deltaX)>Math.abs(e.deltaY))return;e.preventDefault();
  const now=performance.now(),y=e.deltaY*(e.deltaMode===1?18:e.deltaMode===2?innerHeight:1),d=Math.abs(y);
  if(now-last>180||now>rest&&d>40&&d>before*1.7){used=false;sum=0} // a new push, not the tail of the last one
  last=now;before=d;if(used||now<rest)return;sum+=y;if(Math.abs(sum)<20)return;
  used=true;rest=now+650;parts[Math.max(0,Math.min(parts.length-1,here()+Math.sign(sum)))].scrollIntoView()},{passive:false});
}
