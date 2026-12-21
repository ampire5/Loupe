<script>
 import {tick,onDestroy} from 'svelte'
 import SetMap from './Map.svelte'
 let cards=$state.raw([]), labels=$state.raw([]), route=$state.raw({}), pick=$state(0), q=$state('')
 const tr=(en,ru)=>route.ru?ru:en
 const post=(action,id,key)=>window.webkit.messageHandlers.collection.postMessage({action,id,key})
 const art=(s,kind='card')=>'loupe-art://'+kind+'/'+s.id
 const tint=s=>['#9be7e5','#ffcb93','#e2c9ff','#ffaec5'][Array.from(s.studio).reduce((v,c)=>(v*31+c.charCodeAt(0))%997,0)%4]
 const url=k=>'loupe-art://tag/item?'+encodeURIComponent(k)
 const year=y=>y||tr('Undated','Без даты')
 const date=s=>s.month?String(s.day).padStart(2,'0')+'.'+String(s.month).padStart(2,'0')+'.'+s.year:year(s.year)
 const studio=s=>s.studio||tr('Other','Другие')
 const key=r=>JSON.stringify([r.name,r.value])
 const groups=(rows,fn)=>{
  const map=new globalThis.Map()
  for(const s of rows){let k=fn(s);if(!map.has(k))map.set(k,[]);map.get(k).push(s)}
  return Array.from(map,([name,items])=>({name,items}))
 }
 let sorted=$derived([...cards].sort((a,b)=>b.year-a.year||b.month-a.month||b.day-a.day||b.id-a.id))
 let studios=$derived(groups(sorted,s=>s.studio).sort((a,b)=>b.items.length-a.items.length))
 let years=$derived(groups(sorted,s=>s.year))
 let selection=$derived(route.name==='year'?sorted.filter(s=>s.year===route.value):route.name==='studio'?sorted.filter(s=>s.studio===route.value):sorted)
 let months=$derived(groups(selection,s=>s.month).map(g=>({...g,studios:groups(g.items,s=>s.studio).sort((a,b)=>a.name.localeCompare(b.name))})))
 let current=$derived(cards.find(s=>s.id===route.value))
 let featured=$derived(studios.map(g=>g.items.reduce((a,b)=>a.count>=b.count?a:b)))
 let hero=$derived(featured[pick]||featured[0])
 let favorites=$derived(sorted.filter(s=>route.saved?.includes(s.id)))
 let other=$derived(sorted.filter(s=>favorites.some(f=>s.studio===f.studio)&&!route.saved.includes(s.id)).slice(0,6))
 let matches=$derived(selection.filter(s=>q.toLowerCase().trim().split(/\s+/).every(w=>(s.name+' '+s.studio+' '+s.year).toLowerCase().includes(w))))
 let featuredTags=$derived(labels.map(t=>({...t,group:['events','people'].includes(t.group)?t.group:'stories'})).sort((a,b)=>b.count-a.count))
 let anchors=new globalThis.Map()
 const visible=new IntersectionObserver(entries=>{
  for(const {target,isIntersecting} of entries){
   if(isIntersecting)target.src=target.dataset.image
   else if(target.hasAttribute('src')){target.style.opacity='0';target.removeAttribute('src')}
  }
 },{rootMargin:'290px 220px'})
 function loadImage(node,src){
  node.dataset.image=src
  visible.observe(node)
  return {update(url){node.dataset.image=url;if(node.hasAttribute('src'))node.src=url},destroy(){visible.unobserve(node)}}
 }
 window.catalog=d=>{cards=d.cards;labels=d.labels}
 window.resizeTiles=n=>document.documentElement.style.setProperty('--size',n+'px')
 window.route=async r=>{
  const change=key(route)!==key(r)
  if(change&&route.name)anchors.set(key(route),[window.scrollY,q])
  const [y,query]=anchors.get(key(r))||[0,'']
  if(change)q=query
  route=r;window.resizeTiles(r.size)
  await tick()
  if(change)window.scrollTo(0,y)
  document.body.dataset.screen=route.name
 }
 onDestroy(()=>{visible.disconnect();delete window.catalog;delete window.route;delete window.resizeTiles})
 const summary=n=>tr(n+' sets','Сетов · '+n)
 const photo=n=>tr(n+' photos','Фото · '+n)
</script>
{#snippet picture(src,alt='')}
 <img use:loadImage={src} draggable="false" decoding="async" {alt} onerror={e=>e.currentTarget.style.opacity='0'} onload={e=>e.currentTarget.style.opacity='1'}/>
{/snippet}
{#snippet grid(rows,kind='set')}
 <div class="grid">
 {#each rows as row (kind==='set'?row.id:row.name)}
  {@const s=kind==='set'?row:kind==='year'?row.items[0]:row.items.reduce((a,b)=>a.count>=b.count?a:b)}
  {@const title=kind==='set'?s.name:kind==='year'?year(s.year):studio(s)}
  <button class="poster" style:--tone={tint(s)} onclick={()=>post(kind,s.id)} title={String(title)}>
    <div class="art">{@render picture(art(s))}
     <span class="number">{kind==='set'?photo(s.count):summary(row.items.length)}</span>
    </div>
    <strong>{title}</strong>
    {#if kind==='set'}<small>{date(s)} · {studio(s)}</small>{/if}
  </button>
 {/each}
 </div>
{/snippet}
{#snippet stage(s,detail)}
 <div class="stage" style:--tone={tint(s)}>
  <div class="backdrop">{@render picture(art(s,'art'))}</div>
  <div class="copy">
   <div class="facts"><button onclick={()=>post('studio',s.id)}>{studio(s)}</button><button onclick={()=>post('year',s.id)}>{date(s)}</button><span>{photo(s.count)}</span></div>
   <h1 title={s.name}>{s.name}</h1>
   <div class="actions">
    <button class="primary" disabled={detail&&route.offline} onclick={()=>post('open',s.id)}>
     <svg viewBox="0 0 20 20"><path d="M2 2h7v7H2zm9 0h7v7h-7zM2 11h7v7H2zm9 0h7v7h-7z"/></svg>
     {detail&&route.offline?tr('Offline','Диск отключён'):tr('Open full set','Открыть весь сет')}
    </button>
    {#if !detail}<button onclick={()=>post('set',s.id)}>{tr('Set map','Карта сета')} ↗</button>{/if}
    <button class="heart" aria-label={tr('Save set','Избранное')} aria-pressed={route.saved.includes(s.id)} onclick={()=>post('heart',s.id)}>{route.saved.includes(s.id)?'♥':'♡'}</button>
   </div>
  </div>
 </div>
{/snippet}
{#snippet rail(group,title)}
 {@const person=group==='people'}
 <h2><button onclick={()=>post('search')}>{title} ›</button></h2>
 <div class="rail" class:people={person}>
 {#each featuredTags.filter(t=>t.group===group).slice(0,16) as t (t.key)}
  <div class="tag">
   <button class="sample" onclick={e=>post(e.shiftKey?'add':'filter',null,t.key)}>
    <div class="face">{@render picture(url(t.key))}</div>
    <strong>{t.name}</strong><small>{photo(t.count)}</small>
   </button>
   <button class="add" aria-label={tr('Add filter ','Добавить условие ')+t.name} title={tr('Add filter · Shift-click','Добавить условие · Shift-клик')} onclick={()=>post('add',null,t.key)}>+</button>
  </div>
 {/each}
 </div>
{/snippet}
{#if route.name}
<main class:focus={['year','studio','detail'].includes(route.name)} class:detail={route.name==='detail'}>
 {#if route.name==='detail'&&current}
  {@render stage(current,true)}
  {#key current.id}<SetMap set={current} {route} {tr} {post}/>{/key}
  {@const more=sorted.filter(s=>s.studio===current.studio&&s.id!==current.id).slice(0,6)}
  {#if more.length}<h2><button onclick={()=>post('studio',current.id)}>{studio(current)} ›</button></h2>{@render grid(more)}{/if}
 {:else}
  <header>
   <div class="heading"><h2>{route.name==='year'?year(route.value):route.name==='studio'?route.value:route.name==='years'?tr('Years','По годам'):route.name==='studios'?tr('Studios','Студии'):tr('Photo sets','Фотосеты')}</h2>
   <small>{q?matches.length:selection.length}</small></div>
   {#if route.name==='years'}<button class="switch" onclick={()=>post('modified')}>{route.modified?tr('Modified','Изменено'):tr('Set date','Дата сета')} ⇄</button>{/if}
   <input type="search" bind:value={q} placeholder={tr('Set, studio or year','Сет, студия или год')}/>
  </header>
  {#if q}
   {@render grid(matches)}
   {#if !matches.length}<p>{tr('No matching sets','Нет совпадений')}</p>{/if}
  {:else if route.name==='home'&&hero}
   {@render stage(hero,false)}
   <div class="rail reel">
    {#each featured as s,i (s.id)}
     <button title={s.name} style:--tone={tint(s)} aria-pressed={hero===s} onclick={()=>pick=i}>{@render picture(art(s))}<span>{studio(s)}</span></button>
    {/each}
   </div>
   {#if favorites.length}<h2>{tr('Saved sets','Избранные сеты')}</h2>{@render grid(favorites)}{/if}
   {#if other.length}<h2>{tr('More from saved studios','Ещё от студий из избранного')}</h2>{@render grid(other)}{/if}
   {#if featuredTags.some(t=>t.group==='stories')}{@render rail('stories',tr('Genres','Жанры'))}{/if}
   {#if featuredTags.some(t=>t.group==='people')}{@render rail('people',tr('Cast','Актёры'))}{/if}
   {#if featuredTags.some(t=>t.group==='events')}{@render rail('events',tr('Events','События'))}{/if}
   <h2><button onclick={()=>post('studios')}>{tr('Studios','Студии')} ›</button></h2>{@render grid(studios.slice(0,8),'studio')}
   <h2><button onclick={()=>post('years')}>{tr('By year','По годам')} ›</button></h2>{@render grid(years,'year')}
  {:else if route.name==='years'}
   {@render grid(years,'year')}
  {:else if route.name==='studios'}
   {@render grid(studios,'studio')}
  {:else if route.name==='year'}
   {#each months as month (month.name)}
    <section><h2 class="month">{month.name?new Date(2000,month.name-1,1).toLocaleString(route.ru?'ru':'en',{month:'long'}):tr('Month unknown','Без месяца')} {year(route.value)}</h2>
    {#each month.studios as g (g.name)}
     <h3><button onclick={()=>post('studio',g.items[0].id)}>{studio(g.items[0])} ›</button> <small>{g.items.length}</small></h3>
     {@render grid(g.items)}
    {/each}
    </section>
   {/each}
  {:else}
   {@render grid(sorted===selection?sorted:selection)}
  {/if}
 {/if}
</main>
{/if}
<style>
 :global(html){color-scheme:dark;--mint:#91dfe4;--ink:#131418;--sub:#b2b5c0;font:14px -apple-system,sans-serif;user-select:none;background:var(--ink)}
 :global(*){box-sizing:border-box}
 :global(button){background:none;border:0;font:inherit;color:inherit;padding:0;cursor:pointer;text-align:inherit}
 :global(button:hover){color:var(--mint)}
 :global(button:disabled){opacity:.5;cursor:default}
 :global(button:focus-visible),input:focus{outline:2px solid var(--mint);outline-offset:2px}
 :global(img){width:100%;height:100%;object-fit:cover;display:block}
 main{padding:0 4px 48px;max-width:2048px;margin:auto}
 .focus{max-width:1160px}.detail{max-width:1010px}
 header,.heading,.facts,.actions,.rail{display:flex;align-items:center;gap:12px}
 header{margin:2px 0 16px;flex-wrap:wrap}
 input,.switch{border:1px solid #ffffff16;background:#22242b;border-radius:9px;color:white;font:inherit;padding:7px 12px}
 input{margin-left:auto;width:min(42%,310px)}
 h1,h2,h3{margin:0;letter-spacing:-.025em;line-height:1.12}
 h2{font-size:23px;margin:28px 0 14px}header h2{margin:0}
 h3{font-size:17px;margin:18px 0 12px}
 .month{position:sticky;top:0;background:var(--ink);padding:12px 0;color:var(--mint);z-index:3;text-transform:capitalize}
 small{font-size:13px;font-weight:450;color:var(--sub);letter-spacing:0}
 .stage,.reel button,.art,.face{position:relative;isolation:isolate;background:linear-gradient(130deg,#222c3d,#171a21);overflow:hidden;border-radius:14px}
 .stage{border-radius:20px;min-height:clamp(260px,26vw,405px);display:flex;align-items:end;background:#0f1623}
 .detail .stage{min-height:210px}
 .backdrop{position:absolute;inset:0 0 0 27%;z-index:-2}
 .backdrop img{object-position:50% 37%}
 .stage:after{content:"";position:absolute;inset:0;background:linear-gradient(90deg,#0f1623 27%,#0f1623d9 45%,transparent 85%),linear-gradient(transparent 30%,#060910af);z-index:-1}
 .copy{padding:clamp(18px,2.4vw,42px);max-width:74%}
 .facts{flex-wrap:wrap;font-size:13px;font-weight:550;color:#dee4ee;gap:6px 14px}.facts button:first-child{color:var(--tone);font-weight:700}
 h1{font-size:clamp(28px,3.2vw,55px);font-weight:740;margin:14px 0 21px;display:-webkit-box;-webkit-line-clamp:3;-webkit-box-orient:vertical;overflow:hidden;overflow-wrap:anywhere;text-wrap:balance}
 .detail h1{font-size:clamp(25px,3vw,36px)}
 .actions{flex-wrap:wrap;gap:9px}
 .actions button{display:flex;align-items:center;gap:7px;background:#ffffff21;color:white;font-weight:600;padding:0 15px;height:36px;border-radius:18px}
 .actions button:hover{background:#ffffff39}.actions .primary{background:var(--tone);color:#101722}.actions .primary:hover{background:white}
 svg{width:15px;fill:currentColor}.actions .heart{font:22px -apple-system;width:36px;justify-content:center}.heart[aria-pressed=true]{color:#ff989e}
 .rail{overflow-x:auto;padding:4px;margin:0 -4px;align-items:start;scroll-snap-type:x proximity}
 .rail>*{scroll-snap-align:start}
 .reel{margin-top:10px}.reel button{flex:1 0 clamp(126px,13vw,232px);aspect-ratio:1.94;border-radius:11px}
 .reel button[aria-pressed=true]{outline:2px solid var(--tone);outline-offset:2px}
 .reel span,.number,.add{position:absolute;color:white}
 .reel span{inset:auto 0 0;white-space:nowrap;overflow:hidden;text-overflow:ellipsis;background:linear-gradient(transparent,#050814f2);padding:21px 11px 9px;font-weight:650;font-size:13px}
 .grid{display:grid;grid-template-columns:repeat(auto-fill,minmax(min(100%,var(--size)),1fr));gap:20px 15px}
 .poster{display:flex;flex-direction:column;align-items:start;min-width:0;border-radius:12px;text-align:left}
 .art{width:100%;aspect-ratio:1.46}
 .number{bottom:8px;right:8px;font-weight:600;font-size:11px;background:#10131bdb;border-radius:6px;padding:4px 7px}
 strong{display:-webkit-box;-webkit-box-orient:vertical;-webkit-line-clamp:2;overflow:hidden;overflow-wrap:anywhere;margin:8px 0 4px;font-weight:630;line-height:1.24}
 .poster:hover{color:var(--tone)}.poster:hover .art,.tag:hover .face{box-shadow:0 0 0 2px var(--tone,var(--mint))}
 .tag{position:relative;flex:0 0 var(--size)}.face{width:100%;aspect-ratio:1.46}.sample{width:100%;text-align:left}
 .people .tag{flex-basis:calc(var(--size)*.58)}.people .sample{text-align:center}.people .face{aspect-ratio:1;border-radius:50%}
 .add{top:4px;right:3px;border-radius:50%;width:26px;height:26px;display:grid;place-items:center;background:#141822e8;font-size:21px}
 @media(max-width:680px){.copy{max-width:95%}.stage:after{background:linear-gradient(90deg,#0f1623 26%,#0f162360),linear-gradient(transparent,#080c14cd)}.facts{font-size:12px}header h2{font-size:19px}}
</style>
