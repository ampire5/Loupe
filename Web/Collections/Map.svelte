<script>
 import {onDestroy} from 'svelte'
 let {set,route,tr,post}=$props()
 import {nearest,spans,peopleCounts} from './timeline.mjs'
 let length=$derived(route.length??set.count)
 let cursor=$state(null)
 let center=$derived(Math.min(cursor??route.frame??0,Math.max(0,length-1)))
 let frames=$derived(Array.from({length:Math.min(9,length)},(_,j)=>Math.max(0,Math.min(length-9,center-4))+j))
 let rows=$derived([...route.tracks].sort((a,b)=>b.hits.length-a.hits.length||a.name.localeCompare(b.name)))
 const detail=r=>['counts','cast','lab'].includes(r.group)
 let genres=$derived(rows.filter(r=>!detail(r)&&!['events','people','objects'].includes(r.group)))
 let objects=$derived(rows.filter(r=>r.group==='objects'))
 let cast=$derived(rows.filter(r=>r.group==='people'))
 let events=$derived(rows.filter(r=>r.group==='events'))
 let details=$derived(rows.filter(detail))
 let population=$derived(peopleCounts(details))
 let hover=$state(null), image=$state(null), timer
 function target(e,a){
  if(e.detail===0&&e.type==='click')return nearest(a,center)
  const rect=e.currentTarget.getBoundingClientRect()
  // WebKit truncates MouseEvent.clientX but can preserve fractions on pointermove.
  return nearest(a,Math.floor((Math.floor(e.clientX)-rect.left)*length/rect.width))
 }
 function open(i,key){
  window.webkit.messageHandlers.collection.postMessage({action:key?'photo':'frame',id:set.id,key:key??'',index:i})
 }
 function selectFrame(i){
  cursor=i
  if(!route.offline)open(i)
 }
 function move(e,r){
  const i=target(e,r.hits)
  if(i!==hover?.i||hover?.key!==r.key){
   clearTimeout(timer)
   image=null
   timer=setTimeout(()=>image=i,45)
  }
  hover={i,key:r.key,x:Math.max(112,Math.min(innerWidth-112,e.clientX)),y:e.clientY>174?e.clientY-164:e.clientY+18}
 }
 function clear(){clearTimeout(timer);image=null;hover=null}
 onDestroy(clear)
</script>
<svelte:window onscroll={clear} onblur={clear}/>
{#snippet track(r,isPopulation=false)}
 <div class="row" class:who={r.group==='people'} class:event={r.group==='events'} class:population={isPopulation}>
  {#if isPopulation}
   <span>{tr('People in frame','Людей в кадре')}</span>
  {:else}
   <div class="label">
    <button title={r.name} onclick={e=>post(e.shiftKey?'add':'topic',null,r.key)}>{r.name}</button>
    <button class="plus" aria-label={tr('Add filter ','Добавить условие ')+r.name} onclick={()=>post('add',null,r.key)}>+</button>
   </div>
  {/if}
  <button class="track" disabled={route.offline} aria-label={tr('Open matching photo · ','Открыть кадр · ')+(r.name??tr('People','Люди'))}
   onpointermove={e=>move(e,r)} onpointerleave={clear}
   onclick={e=>{const index=target(e,r.hits);clear();cursor=index;open(index,isPopulation?null:r.key)}}>
   {#if isPopulation}
    {#each r.runs as run}
     <i style:left={run.start/length*100+'%'} style:width={(run.end-run.start)/length*100+'%'} style:height={Math.min(100,18+run.count*14)+'%'}></i>
    {/each}
   {:else}
    {#each spans(r) as run}
     <i class:weak={run.weak} class:bridge={run.bridge} class:point={r.group==='events'&&run.end-run.start===1}
      style:left={run.start/length*100+'%'} style:width={(run.end-run.start)/length*100+'%'}></i>
    {/each}
   {/if}
   <b style:left={100*((hover?.i??center)+.5)/length+'%'}></b>
  </button>
  {#if isPopulation}
   {@const n=population.values.get(hover?.i??center)}
   <span class="number">{n===6?'6+':n??'—'}</span>
  {:else}
   <button class="count" disabled={route.offline} title={tr('Show matches in grid','Показать совпадения в сетке')} onclick={()=>post('subset',set.id,r.key)}>
    {r.hits.length} <svg viewBox="0 0 16 16"><path d="M1 1h6v6H1zm8 0h6v6H9zm-8 8h6v6H1zm8 0h6v6H9z"/></svg>
   </button>
  {/if}
 </div>
{/snippet}
{#snippet group(title,items)}
 {#if items.length}
  <h3>{title}</h3>
  {#each items as r (r.key)}{@render track(r)}{/each}
 {/if}
{/snippet}
<section>
 <h2>{tr('Set map','Карта сета')}</h2>
 {#if length}
  <div class="strip">
   {#each frames as i (i)}
    <button class:chosen={center===i} aria-label={tr('Open frame ','Открыть кадр ')+(i+1)} onclick={()=>selectFrame(i)}>
     <img alt="" draggable="false" src={'loupe-art://frame/'+set.id+'/'+i} />
     <span>{i+1}</span>
    </button>
   {/each}
  </div>
  <div class="seek">
   <button aria-label={tr('Previous','Назад')} disabled={!center} onclick={()=>cursor=center-1}>‹</button>
   <input type="range" aria-label={tr('Frame','Кадр')} min="0" max={length-1} value={center} oninput={e=>cursor=+e.currentTarget.value}/>
   <button aria-label={tr('Next','Вперёд')} disabled={center===length-1} onclick={()=>cursor=center+1}>›</button>
   <button class="open" disabled={route.offline} onclick={()=>open(center)}>{tr('Open','Открыть')} #{center+1}</button>
  </div>
  <div class="matches">
   <strong>#{center+1}</strong>
   {#each [...cast,...genres,...events,...objects].filter(r=>r.hits.includes(center)) as r (r.key)}
    <button class:person={r.group==='people'} onclick={()=>post('topic',null,r.key)}>{r.name}</button>
   {:else}
    <span>{tr('No labels on this photo','Нет меток на этом фото')}</span>
   {/each}
  </div>
 {/if}
 <p>{tr('Click a track to open a frame. The number opens all matches. Fainter marks indicate lower scores.','Дорожка откроет кадр, число справа — все совпадения. Бледные метки означают более низкую оценку.')}</p>
 {@render group(tr('Genres','Жанры'),genres)}
 {@render group(tr('Objects','Объекты'),objects)}
 {@render group(tr('Cast','Актёры'),cast)}
 {@render group(tr('Events','События'),events)}
 {#if population.hits.length}{@render track(population,true)}{/if}
 {#if details.length}
  <details>
   <summary>{tr('Details and counts','Детали и количество')} · {details.length}</summary>
   {#each details as r (r.key)}{@render track(r)}{/each}
  </details>
 {/if}
</section>
{#if hover}
 <aside style:left={hover.x+'px'} style:top={hover.y+'px'}>
  {#if image===hover.i}
   {#key image}<img src={'loupe-art://frame/'+set.id+'/'+image} alt="" onerror={e=>e.currentTarget.style.visibility='hidden'}/>{/key}
  {/if}
  <span>#{hover.i+1}</span>
 </aside>
{/if}
<style>
 .matches{display:flex;align-items:center;gap:6px;flex-wrap:wrap;margin:12px 0;color:#bdc6d5}
 .matches button{background:#293649;color:#bfdbff;padding:5px 10px;border-radius:12px}
 .matches button.person{background:#193e39;color:#9cebd5}
 .matches button:hover{background:#42536b;color:white}
 .strip,.seek,.label,.count{display:flex;align-items:center;gap:6px}
 .strip{margin:14px 0 8px}
 .strip button{flex:1;min-width:0;max-width:110px;position:relative;aspect-ratio:1.22;background:#252a34;border-radius:7px;overflow:hidden}
 .strip span{position:absolute;bottom:0;right:0;padding:2px 5px;background:#090d15de;color:white;font-size:11px;border-radius:5px 0 0}
 .strip .chosen{outline:2px solid var(--mint);outline-offset:1px}
 .seek{gap:10px;margin:10px 0}
 .seek input{flex:1;min-width:50px;accent-color:var(--mint)}
 .seek button{font-size:21px;text-align:center;min-width:26px}
 .seek .open{font-size:13px;color:var(--mint);font-weight:600}
 .label button:first-child{overflow:hidden;text-overflow:ellipsis;white-space:nowrap;font-size:13px}
 .plus{font-size:16px;color:var(--sub);padding:2px 4px}
 h3,summary{font-weight:600;font-size:14px;margin:16px 0 6px}
 summary{cursor:pointer;color:var(--sub)}
 details{border-top:1px solid #fff2;margin-top:16px}
 .number{text-align:right;font-variant-numeric:tabular-nums}
 .row.event{--tone:#ffa9bd}
 .row.population{--tone:#98bfff;margin-top:12px}
 .population i{top:auto}
 i.weak{opacity:.58}
 i.bridge{opacity:.3;top:44%;bottom:44%}
 i.point{min-width:4px;border-radius:4px}
 section{margin:auto;max-width:850px}
 h2{font-size:22px;margin:0}
 p{color:var(--sub);font-size:13px;margin:6px 0 14px}
 .row{--tone:var(--mint);display:grid;align-items:center;grid-template-columns:min(29%,185px) minmax(0,1fr) 68px;gap:10px;padding:4px 6px;margin:0 -6px;border-radius:9px}
 .row.who{--tone:#ffcf95}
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
