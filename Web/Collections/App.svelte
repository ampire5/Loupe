<script>
 import {tick,onDestroy} from 'svelte'
 import {studiosFor,topicPager} from './topics.mjs'
 import {category,directoryTags,directoryOrder,matchLabel,variants} from './categories.mjs'
 import Filters from './Filters.svelte'
 import SetMap from './Map.svelte'
 let cards=$state.raw([]), labels=$state.raw([]), route=$state.raw({}), pick=$state(0), q=$state('')
 const tr=(en,ru)=>route.ru?ru:en
 const post=(action,id,key)=>window.webkit.messageHandlers.collection.postMessage({action,id,key})
 let crop=$state(false), genre=$state('all'), results=$state.raw(null)
 window.cropTiles=value=>crop=value
 window.filtered=d=>{if(route.name==='search'&&route.generation===d.generation)results={...results,...d}}
 const art=(s,kind=crop?'card':'art')=>'loupe-art://'+kind+'/'+s.id
 const tint=s=>['#9be7e5','#ffcb93','#e2c9ff','#ffaec5'][Array.from(s.studio).reduce((v,c)=>(v*31+c.charCodeAt(0))%997,0)%4]
 const url=k=>'loupe-art://'+(crop?'tag':'tagfit')+'/item?'+encodeURIComponent(k)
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
 let featuredTags=$derived(directoryTags(labels))
 let quantities=$derived(variants(labels,route.value))
 const limit=48
 let selectedStudio=$state(null), order=$state('mix')
 let photos=$state(false),online=$state(false),directorySort=$state('count'),offset=$state(0)
 const jump=n=>{offset=n;window.scrollTo(0,0)}
 const openMatch=(id,index)=>window.webkit.messageHandlers.collection.postMessage({action:'match',id,index,key:route.value})
 let directoryRows=$derived(featuredTags.filter(t=>(route.name==='people'?t.group==='people':t.group!=='people'&&
   (genre==='all'||(genre==='events'?t.group==='events':category(t)===genre)))&&matchLabel(t,q))
   .sort(directoryOrder(directorySort)))
 let membership=$derived(new globalThis.Map((route.albums??[]).map(a=>[a.id,a])))
 let candidates=$derived(matches.filter(s=>membership.has(s.id)&&(!online||!membership.get(s.id).offline)).map(s=>({...s,hits:membership.get(s.id).count,offline:membership.get(s.id).offline})))
 let byStudio=$derived(studiosFor(candidates))
 let studioIndex=$derived(byStudio.findIndex(g=>g.name===selectedStudio))
 let albumGroups=$derived(selectedStudio===null?byStudio:studioIndex<0?[]:[byStudio[studioIndex]])
 let setCount=$derived(albumGroups.reduce((n,g)=>n+g.items.length,0))
 let frameCount=$derived(albumGroups.reduce((n,g)=>n+g.frames,0))
 let total=$derived(photos?frameCount:setCount)
 let pageStart=$derived(Math.min(offset,Math.max(0,Math.ceil(total/limit)-1)*limit))
 let pageForTopic=$derived(topicPager(albumGroups,order))
 let topicRows=$derived(pageForTopic(pageStart,limit,photos))
 function chooseStudio(i){
  selectedStudio=byStudio[i]?.name??null
  jump(0)
 }
 function stepStudio(delta){
  chooseStudio(studioIndex<0?(delta>0?0:byStudio.length-1):(studioIndex+delta+byStudio.length)%byStudio.length)
 }
 function changePage(value){
  if(!Number.isInteger(value))return
  jump(Math.max(0,Math.min(Math.ceil(total/limit),value)-1)*limit)
 }
 let offlineCount=$derived((route.albums??[]).reduce((n,s)=>n+(s.offline?s.count:0),0))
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
  if(change&&route.name)anchors.set(key(route),[window.scrollY,q,photos,online,directorySort,offset,selectedStudio,order])
  const [y,query,frames,live,sortMode,start,chosen=null,sorting='mix']=anchors.get(key(r))||[0,'',false,false,'count',0]
  if(change){q=query;photos=frames;online=live;directorySort=sortMode;offset=start;selectedStudio=chosen;order=sorting}
  crop=r.crop
  if(r.name==='search')results=null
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
{#snippet pager(total)}
 {#if total>limit}
  <div class="pager">
   <button class="switch" disabled={!offset} onclick={()=>jump(offset-limit)}>‹ {tr('Previous','Назад')}</button>
   <small>{offset+1}–{Math.min(total,offset+limit)} / {total}</small>
   <button class="switch" disabled={offset+limit>=total} onclick={()=>jump(offset+limit)}>{tr('Next','Далее')} ›</button>
  </div>
 {/if}
{/snippet}
{#snippet tile(t)}
 <div class="tag">
  <button class="sample" onclick={e=>post(e.shiftKey?'add':'topic',null,t.key)}>
   <div class="face"><span class="initial">{t.name.slice(0,1).toUpperCase()}</span>{@render picture(url(t.key))}</div>
   <strong>{t.name}</strong><small>{#if t.group==='events'}<em>{tr('Event','Событие')}</em> · {/if}{photo(t.count)}</small>
   {#if t.offline}<small class="missing">{tr('Offline','Не в сети')} · {t.offline}</small>{/if}
  </button>
  <button class="add" aria-label={tr('Add filter ','Добавить условие ')+t.name} title={tr('Add filter · Shift-click','Добавить условие · Shift-клик')} onclick={()=>post('add',null,t.key)}>+</button>
 </div>
{/snippet}
{#snippet directory(people)}
 <header>
  {#if people}
   <div class="heading"><h2>{tr('Cast','Актёры')}</h2><small>{directoryRows.length}</small></div>
  {:else}
   <div class="toggle">
    {#each ['all','stories','objects'] as g,i}
     <button aria-pressed={genre===g||(g==='stories'&&genre==='events')} onclick={()=>{genre=g;jump(0)}}>{[tr('All','Все'),tr('Genres','Жанры'),tr('Objects','Объекты')][i]}</button>
    {/each}
   </div>
  {/if}
  <select class="switch" aria-label={tr('Sort categories','Сортировка категорий')} bind:value={directorySort} onchange={()=>jump(0)}>
   <option value="count">{tr('Most photos','По числу фото')}</option>
   {#if !people}<option value="attention">Attention</option>{/if}
   <option value="name">A–Z</option>
  </select>
  <input type="search" bind:value={q} oninput={()=>offset=0} placeholder={people?tr('Find a person','Найти человека'):tr('Find a genre, event or object','Найти жанр, событие или объект')}/>
 </header>
 {#each (people?['people']:['stories','objects']) as group}
  {@const entries=directoryRows.filter(t=>category(t)===group)}
  {#if entries.length || (group==='stories'&&genre==='events')}
   <section class:objects={group==='objects'}>
    {#if !people}
     <div class="heading category">
      <h2>{group==='objects'?tr('Objects','Объекты'):tr('Genres','Жанры')}</h2>
      <small>{entries.length}</small>
      {#if group==='stories'&&featuredTags.some(t=>t.group==='events')}
       <button class="switch" aria-pressed={genre==='events'} onclick={()=>{genre=genre==='events'?'stories':'events';jump(0)}}>{tr('Events only','Только события')}</button>
      {/if}
     </div>
    {/if}
    <div class="grid catalog" class:people>
     {#each entries.slice(offset,offset+limit) as t (t.key)}{@render tile(t)}{/each}
    </div>
    {#if genre==='all'&&entries.length>limit&&!people}
     <button class="switch" onclick={()=>{genre=group;jump(0)}}>{tr('Show all','Показать все')} · {entries.length} ›</button>
    {:else}
     {@render pager(entries.length)}
    {/if}
   </section>
  {/if}
 {/each}
 {#if !directoryRows.length}<p>{tr('No matching labels','Нет подходящих меток')}</p>{/if}
{/snippet}
{#snippet profile()}
 {@const person=route.group==='people'}
 {@const object=['counts','objects'].includes(route.group)}
 <div class="profile" class:people={person}>
  <div class="face"><span class="initial">{route.title.slice(0,1)}</span>{@render picture(url(route.value))}</div>
  <div>
   <button class="crumb" onclick={()=>{if(!person){genre=object?'objects':'stories';anchors.delete(key({name:'genres'}))}post(person?'people':'genres')}}>{person?tr('Cast','Актёры'):object?tr('Objects','Объекты'):tr('Genres','Жанры')} ›</button>
   <h1>{route.title}</h1>
   <small>{summary(setCount)} · {photo(frameCount)} · {tr('Studios','Студии')} {albumGroups.length}</small>
  </div>
  <button class="switch" onclick={()=>post('add',null,route.value)}>+ {tr('Filter','В фильтр')}</button>
 </div>
 {#if quantities.length>1}
  <div class="quantity">
   <small>{tr('In frame','В кадре')}</small>
   {#each quantities as t (t.key)}
    <button class="switch" aria-pressed={t.key===route.value} title={t.name} onclick={()=>post('topic',null,t.key)}>
     {t.family===t.key?tr('Any count','Любое число'):t.name.split('×').at(-1).trim()} · {t.count}
    </button>
   {/each}
  </div>
 {/if}
 {#if offlineCount}
  <p class="notice">{tr(offlineCount+' photos with no matching mount. Check the drive or share address. Cached previews remain available.', 'Нет исходного подключения для '+offlineCount+' фото. Проверьте диск или адрес сетевого ресурса. Сохранённые эскизы доступны.')}</p>
 {/if}
 <header class="controls">
  <div class="toggle">
   <button aria-pressed={!photos} onclick={()=>{photos=false;jump(0)}}>{tr('Sets','Сеты')}</button>
   <button aria-pressed={photos} onclick={()=>{photos=true;jump(0)}}>{tr('Photos','Фото')}</button>
  </div>
  <div class="studio-picker">
   <button disabled={byStudio.length<2} aria-label={tr('Previous studio','Предыдущая студия')} onclick={()=>stepStudio(-1)}>‹</button>
   <select aria-label={tr('Studio','Студия')} value={studioIndex<0&&selectedStudio!==null?-2:studioIndex} onchange={e=>chooseStudio(+e.currentTarget.value)}>
    <option value={-1}>{tr('All studios','Все студии')} · {byStudio.length}</option>
    {#if studioIndex<0&&selectedStudio!==null}<option value={-2} disabled>{selectedStudio||tr('Other','Другие')} · 0</option>{/if}
    {#each byStudio as group,i}
     <option value={i}>{group.name||tr('Other','Другие')} · {photos?group.frames:group.items.length}</option>
    {/each}
   </select>
   <button disabled={byStudio.length<2} aria-label={tr('Next studio','Следующая студия')} onclick={()=>stepStudio(1)}>›</button>
  </div>
  <select class="order" aria-label={tr('Sort results','Сортировка результатов')} bind:value={order} onchange={()=>jump(0)}>
   <option value="mix">{tr('Mix studios','Вперемешку')}</option>
   <option value="newest">{tr('Newest sets first','Сначала новые сеты')}</option>
   <option value="oldest">{tr('Oldest sets first','Сначала старые сеты')}</option>
   <option value="hits">{tr('Most matches','Больше совпадений')}</option>
   <option value="title">{tr('Set name A–Z','По названию сета')}</option>
   <option value="studio">{tr('Group by studio','По студиям')}</option>
  </select>
  {#if offlineCount}<button class="switch" aria-pressed={online} onclick={()=>{online=!online;jump(0)}}>{tr('Available only','Только доступные')}</button>{/if}
  <input type="search" bind:value={q} oninput={()=>offset=0} placeholder={tr('Set, studio or year','Сет, студия или год')}/>
  {#if total>limit}
   <div class="page-index">
    <button disabled={!pageStart} aria-label={tr('Previous page','Предыдущая страница')} onclick={()=>jump(pageStart-limit)}>‹</button>
    <input type="number" min="1" max={Math.ceil(total/limit)} aria-label={tr('Page','Страница')}
     value={pageStart/limit+1} onchange={e=>{changePage(e.currentTarget.valueAsNumber);e.currentTarget.value=String(pageStart/limit+1)}}/>
    <small>/ {Math.ceil(total/limit)}</small>
    <button disabled={pageStart+limit>=total} aria-label={tr('Next page','Следующая страница')} onclick={()=>jump(pageStart+limit)}>›</button>
   </div>
  {/if}
 </header>
 {#each topicRows as g (g.name)}
  <section>
   {#if g.name!==null}<h3><button onclick={()=>post('studio',g.items[0].set.id)}>{studio(g.items[0].set)} ›</button></h3>{/if}
   <div class="grid results" class:photos>
    {#each g.items as entry (entry.set.id+'-'+entry.index)}
     {@const s=entry.set}
     <button class="poster" style:--tone={tint(s)} disabled={photos&&s.offline}
      onclick={()=>photos?openMatch(s.id,entry.index):post('set',s.id)} title={s.name}>
      <div class="art">
       <span class="initial">{tr('No preview','Нет эскиза')}</span>
       {@render picture('loupe-art://match/'+s.id+'/'+entry.index+'?'+encodeURIComponent(route.value))}
       {#if s.offline}<span class="offline">{tr('Offline','Не в сети')}</span>{/if}
       {#if !photos}<span class="number">{s.hits} / {s.count}</span>{/if}
      </div>
      <strong>{s.name}</strong>
      <small><span class="origin">{studio(s)}</span> · {date(s)}{photos?' · '+(entry.index+1)+' / '+s.hits:''}</small>
     </button>
    {/each}
   </div>
  </section>
 {/each}
 {#if !total}<p>{tr('No matches in this selection. Check filters or refresh the index.', 'Нет совпадений. Проверьте фильтры или обновите каталог.')}</p>{/if}
 {@render pager(total)}
{/snippet}
{#snippet rail(group,title)}
 {@const person=group==='people'}
 <h2><button onclick={()=>{if(!person)genre=group;anchors.delete(key({name:'genres'}));post(person?'people':'genres')}}>{title} ›</button></h2>
 <div class="rail" class:people={person}>
  {#each featuredTags.filter(t=>t.group===group).slice(0,16) as t (t.key)}{@render tile(t)}{/each}
 </div>
{/snippet}
{#if route.name}
<main class:fit={!crop} class:focus={['year','studio','detail'].includes(route.name)} class:detail={route.name==='detail'}>
 {#if route.name==='search'}
  <Filters {route} {labels} {results} {tr}/>
 {:else if route.name==='people'||route.name==='genres'}
  {@render directory(route.name==='people')}
 {:else if route.name==='topic'}
  {@render profile()}
 {:else if route.name==='detail'&&current}
  {@render stage(current,true)}
  {#key current.id+'-'+route.frame}<SetMap set={current} {route} {tr} {post}/>{/key}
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
   {#if featuredTags.some(t=>t.group==='objects')}{@render rail('objects',tr('Objects','Объекты'))}{/if}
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
 :global(html){color-scheme:dark;--mint:#91dfe4;--ink:#131418;--sub:#b2b5c0;font:13px -apple-system,sans-serif;user-select:none;background:var(--ink)}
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
 h2{font-size:19px;margin:28px 0 14px}header h2{margin:0}
 h3{font-size:16px;margin:18px 0 12px}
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
 h1{font-size:clamp(23px,2.6vw,34px);font-weight:740;margin:14px 0 21px;display:-webkit-box;-webkit-line-clamp:3;-webkit-box-orient:vertical;overflow:hidden;overflow-wrap:anywhere;text-wrap:balance}
 .detail h1{font-size:clamp(22px,2.5vw,30px)}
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
 .missing{display:block;margin-top:3px;color:#ffcb93}
 .catalog.people{grid-template-columns:repeat(auto-fill,minmax(min(100%,calc(var(--size)*.65)),1fr))}
 .catalog .tag{min-width:0}
 .initial{position:absolute;inset:0;display:grid;place-items:center;font-size:32px;color:#92bcc4;z-index:-1}
 .art .initial{font-size:13px}
 .face img,.art img{opacity:0}
 .profile,.pager,.toggle{display:flex;align-items:center;gap:16px}
 .profile{padding:18px 0;flex-wrap:wrap}
 .profile .face{width:clamp(84px,15vw,148px);flex-shrink:0}
 .profile h1{font-size:clamp(22px,2.5vw,30px);margin:6px 0 10px}
 .profile>div:nth-child(2){flex:1;min-width:140px}
 .crumb{color:var(--mint);font-weight:600}
 .controls{position:sticky;top:0;background:var(--ink);z-index:4;padding:10px 0;border-block:1px solid #ffffff12;gap:8px}
 .controls input[type=search]{width:auto;flex:1 1 160px;min-width:140px;max-width:330px}
 .controls select{font:inherit;background:#24262e;color:inherit;border:0;border-radius:8px;padding:7px 9px;max-width:100%;height:32px;cursor:pointer}
 .studio-picker,.page-index{display:flex;align-items:center;background:#24262e;border-radius:9px}
 .studio-picker select{max-width:clamp(135px,20vw,280px);min-width:0}
 .studio-picker button,.page-index button{width:27px;height:32px;text-align:center;font-size:19px}
 .page-index input{width:60px;margin:0 5px 0 0;padding:4px 6px;border-radius:5px;text-align:center;background:#14171e;font-variant-numeric:tabular-nums}
 .results .art{aspect-ratio:1.16;max-height:max(320px,calc(100vh - 144px))}
 .results small{max-width:100%;overflow:hidden;white-space:nowrap;text-overflow:ellipsis}
 .origin{color:var(--tone);font-weight:550}
 .toggle{gap:2px;background:#24262e;border-radius:10px;padding:3px}
 .toggle button{border-radius:8px;padding:6px 15px}
 .toggle button[aria-pressed=true],.switch[aria-pressed=true]{background:var(--mint);color:#122127;font-weight:600}
 .notice,.offline{color:#ffcb93;background:#36291f;padding:8px 12px;border-radius:8px}
 .offline{position:absolute;top:7px;left:7px;font-size:12px;padding:4px 7px}
 .photos .art{aspect-ratio:1}.photos strong{font-size:13px;-webkit-line-clamp:1}
 .pager{justify-content:center;margin:26px 0}
 .fit :global(img){object-fit:contain}
 .fit .people .face{border-radius:12px}
 .fit img{background:var(--ink)}
 em{font-style:normal;color:#ffcb93}
 .heading.category{margin:22px 0 12px}
 .category h2{margin:0}
 .category .switch{font-size:12px;padding:4px 10px}
 .objects h2{color:#bed4ff}
 .quantity{display:flex;gap:6px;flex-wrap:wrap;align-items:center;margin-bottom:16px}
 .quantity small{margin-right:6px}
</style>
