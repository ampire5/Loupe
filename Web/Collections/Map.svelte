<script>
 import {onDestroy} from 'svelte'
 let {set,route,tr,post}=$props()
 const person=k=>k.startsWith('person:')
 const rows=$derived([...route.tracks].sort((a,b)=>Number(person(b.key))-Number(person(a.key))||a.name.localeCompare(b.name)))
 let hover=$state(null), image=$state(null), timer
 function nearest(e,a){
  if(e.detail===0&&e.type==='click')return a[0]
  const rect=e.currentTarget.getBoundingClientRect()
  const pos=Math.floor((e.clientX-rect.left)*set.count/rect.width)
  let lo=0,hi=a.length
  while(lo<hi){let mid=(lo+hi)>>1;if(a[mid]<pos)lo=mid+1;else hi=mid}
  return lo===0?a[0]:lo===a.length||pos-a[lo-1]<=a[lo]-pos?a[lo-1]:a[lo]
 }
 function move(e,r){
  const i=nearest(e,r.hits)
  if(i!==hover?.i||hover?.key!==r.key){
   clearTimeout(timer)
   image=null
   timer=setTimeout(()=>image=i,45)
  }
  hover={i,key:r.key,x:Math.max(112,Math.min(innerWidth-112,e.clientX)),y:e.clientY>174?e.clientY-164:e.clientY+18}
 }
 function clear(){clearTimeout(timer);image=null;hover=null}
 function runs(list){
  let out=[]
  for(let i of list){
   const last=out.at(-1)
   if(last&&last.end===i)last.end++
   else out.push({start:i,end:i+1})
  }
  return out
 }
 onDestroy(clear)
</script>
<svelte:window onscroll={clear} onblur={clear}/>
<nav>
 {#each rows as r (r.key)}
  <div class:who={person(r.key)}><button onclick={e=>post(e.shiftKey?'add':'filter',null,r.key)}>{r.name}</button><button class="plus" title={tr('Add filter','Добавить условие')} onclick={()=>post('add',null,r.key)}>+</button></div>
 {/each}
</nav>
<section>
 <h2>{tr('Set map','Карта сета')}</h2>
 <p>{tr('Click a track to open a photo. Use the count for all matches.','Нажмите на дорожку, чтобы открыть кадр. Число справа откроет все совпадения.')}</p>
 {#each rows as r (r.key)}
  <div class="row" class:who={person(r.key)}>
   <span>{r.name}</span>
   <button class="track" disabled={route.offline} aria-label={tr('Open matching photo · ','Открыть кадр · ')+r.name}
    onpointermove={e=>move(e,r)} onpointerleave={clear}
    onclick={e=>{let index=nearest(e,r.hits);clear();window.webkit.messageHandlers.collection.postMessage({action:'photo',id:set.id,key:r.key,index})}}>
    {#each runs(r.hits) as run}
     <i style:left={run.start/set.count*100+'%'} style:width={(run.end-run.start)/set.count*100+'%'}></i>
    {/each}
    {#if hover?.key===r.key}<b style:left={100*(hover.i+.5)/set.count+'%'}></b>{/if}
   </button>
   <button class="count" disabled={route.offline} title={tr('Show matches in grid','Показать совпадения в сетке')} onclick={()=>post('subset',set.id,r.key)}>
    {r.hits.length} <svg viewBox="0 0 16 16"><path d="M1 1h6v6H1zm8 0h6v6H9zm-8 8h6v6H1zm8 0h6v6H9z"/></svg>
   </button>
  </div>
 {/each}
</section>
{#if hover&&image===hover.i}
 <aside style:left={hover.x+'px'} style:top={hover.y+'px'}>
  {#key image}<img src={'loupe-art://frame/'+set.id+'/'+image} alt="" onerror={clear}/>{/key}
  <span>#{image+1}</span>
 </aside>
{/if}
<style>
 nav,nav div,.count{display:flex;align-items:center}
 nav{gap:7px;flex-wrap:wrap;margin:16px 0 22px}
 nav div{background:#ffffff0e;border-radius:20px;border:1px solid #ffffff13;color:#e1e3e9}
 nav button{padding:6px 0 6px 10px;font-weight:500;font-size:13px}
 nav .plus{padding:3px 10px 4px 9px;font-size:16px;color:var(--sub)}
 nav .who{background:#ffcf9514;color:#ffcf95}
 section{margin:auto;max-width:850px}
 h2{font-size:22px;margin:0}
 p{color:var(--sub);font-size:13px;margin:6px 0 14px}
 .row{--tone:var(--mint);display:grid;align-items:center;grid-template-columns:min(29%,185px) minmax(0,1fr) 68px;gap:10px;padding:4px 6px;margin:0 -6px;border-radius:9px}
 .row:nth-child(3n){--tone:#c7abfd}.row.who{--tone:#ffcf95}
 .row:hover{background:#ffffff0a}
 .row>span{font-size:13px;overflow-wrap:anywhere}
 .track{height:23px;position:relative;isolation:isolate;background:#262932;overflow:hidden;border-radius:5px;cursor:crosshair}
 i,b{position:absolute;inset:0 auto;background:var(--tone);min-width:1px;pointer-events:none}
 b{background:white;box-shadow:0 0 0 1px #171a22;width:2px}
 .count{font-size:13px;justify-content:end;font-variant-numeric:tabular-nums;gap:7px;padding:6px;color:#dee0e8;border-radius:6px}
 .count:hover{background:#ffffff16}svg{fill:currentColor;width:13px}
 aside{pointer-events:none;position:fixed;z-index:5;transform:translateX(-50%);width:208px;height:146px;border:3px solid #fafafa;border-radius:11px;overflow:hidden;background:#0a0a0c;box-shadow:0 12px 36px #000a}
 aside img{object-fit:contain}aside span{position:absolute;bottom:5px;right:5px;padding:4px 7px;background:#090d15d9;border-radius:5px;font-variant-numeric:tabular-nums}
</style>
