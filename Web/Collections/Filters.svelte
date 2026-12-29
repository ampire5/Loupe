<script>
 import {category as section,directoryTags,matchLabel,variants} from "./categories.mjs"
 let {route,labels,results,tr}=$props()
 let query=$state(''), category=$state(''), limit=$state(48)
 function edit(key,value){
  if(['page','mode','label','studio','order'].includes(key))window.scrollTo(0,0)
  window.webkit.messageHandlers.collection.postMessage({action:'edit',key,value,generation:route.generation})
 }
 const modes=$derived([tr('Photos','Фото'),tr('Sets','Сеты'),tr('Episodes','Эпизоды')])
 const groups=$derived({
  people:tr('Cast','Актёры'),stories:tr('Genres','Жанры'),events:tr('Events','События'),
  cast:tr('Participants','Участники'),camera:tr('Camera','Ракурс'),objects:tr('Objects','Объекты'),
  themes:tr('Themes','Темы'),other:tr('Other','Другие'),lab:tr('Experiments','Эксперименты')
 })
 let available=$derived([...directoryTags(labels),...labels.filter(t=>['cast','lab'].includes(t.group))])
 let categories=$derived(['stories','objects','people','cast','lab'].filter(g=>available.some(t=>section(t)===g)))
 let selected=$derived(new Set(route.labels.map(k=>labels.find(t=>t.key===k)?.family??k)))
 let person=$derived(route.labels.some(k=>k.startsWith('person:')))
 let options=$derived.by(()=>{
  return available.filter(t=>(!category||category===section(t))&&!selected.has(t.key)
    &&(!results?.counts||results.counts[t.key])&&matchLabel(t,query))
   .map(t=>({tag:t,n:results?.counts?.[t.key]??t.count})).sort((a,b)=>b.n-a.n)
 })
 function add(key){edit('label',key);query='';category='';limit=48}
</script>
<div class="filters">
 <aside>
  <h2>{tr('Add a filter','Добавить условие')}</h2>
  <input type="search" placeholder={tr('Find a label…','Найти метку…')} bind:value={query} oninput={()=>limit=48}/>
  <div class="tabs" role="group" aria-label={tr('Category','Раздел')}>
   {#each ['',...categories] as g}
    <button aria-pressed={category===g} onclick={()=>{category=g;limit=48}}>{g?groups[g]:tr('All','Все')}</button>
   {/each}
  </div>
  <div class="options">
   {#each options.slice(0,limit) as {tag,n} (tag.key)}
    <button onclick={()=>add(tag.key)}>
     <span>{tag.name}<small>{groups[tag.group]??tag.group}</small></span>
     <span>{n} ＋</span>
    </button>
   {:else}
    <p>{tr('No labels match','Подходящих меток нет')}</p>
   {/each}
   {#if options.length>limit}<button onclick={()=>limit+=48}>{tr('More','Ещё')} ›</button>{/if}
  </div>
 </aside>
 <section>
  <div class="line">
   <h2>{tr('Filters','Фильтры')}</h2>
   {#if route.folder}
    <select aria-label={tr('Scope','Область')} value={route.scope} onchange={e=>edit('scope',+e.currentTarget.value)}>
     <option value={0}>{tr('All collections','Все коллекции')}</option>
     <option value={1}>{tr('Current set','Текущий сет')}</option>
     {#if route.photo}<option value={2}>{tr('Current photo','Текущее фото')}</option>{/if}
    </select>
   {/if}
   {#if route.bookmarks.length}
    <select aria-label={tr('Saved filters','Сохранённые фильтры')} onchange={e=>{edit('restore',+e.currentTarget.value);e.currentTarget.selectedIndex=0}}>
     <option value="-1" disabled selected>{tr('Saved','Сохранённые')}</option>
     {#each route.bookmarks as b,i}<option value={i}>{b.name} · {modes[b.mode]}{b.whole?tr(' · in set',' · в сете'):''}</option>{/each}
    </select>
   {/if}
   {#if route.labels.length}
    <button aria-pressed={route.pinned} onclick={()=>edit('save')}>{route.pinned?tr('Unsave','Убрать из сохранённых'):tr('Save','Сохранить')}</button>
    <button onclick={()=>edit('clear')}>{tr('Clear','Сбросить')}</button>
   {/if}
  </div>
  <div class="line">
   {#each route.labels as label,i}
    {@const quantities=variants(labels,label)}
    <div class="condition">
     <button class="chip" onclick={()=>edit('label',label)}>{route.names[i]}　×</button>
     {#if quantities.length>1}
      <select aria-label={tr('Count in frame','Количество в кадре')} value={label} onchange={e=>edit('label',e.currentTarget.value)}>
       {#each quantities as t}
        <option value={t.key}>{t.family===t.key?tr('Any count','Любое число'):t.name.split('×').at(-1).trim()}</option>
       {/each}
      </select>
     {/if}
    </div>
   {/each}
   {#if person&&route.scope!==2}
    <label><input type="checkbox" checked={route.whole} onchange={()=>edit('whole')}/> {tr('Cast anywhere in set','Актёры в любом кадре сета')}</label>
   {/if}
  </div>
  <div class="line modes">
   {#each modes as mode,i}
    <button aria-pressed={route.mode===i} onclick={()=>edit('mode',i)}>{mode}</button>
   {/each}
   {#if results?.total}
    <button class="show" onclick={()=>edit('show')}>{tr('Open grid','Открыть сетку')} · {results.total}</button>
   {/if}
  </div>
  <p>{[tr('Each matching photo','Каждое подходящее фото'),tr('One card per set with matching photos','Одна карточка на сет с подходящими фото'),tr('Consecutive matches in the same set','Серии подходящих фото подряд внутри сета')][route.mode]}</p>
  {#if !route.labels.length}
   <p>{route.scope===2?tr('Pick a label from this photo to explore the set.','Выберите метку фото для поиска по сету.'):tr('Choose a label to see matches. Add more to narrow the results.','Выберите метку, чтобы увидеть совпадения. Добавьте ещё, чтобы сузить поиск.')}</p>
  {:else if !results}<p role="status">{tr('Searching…','Поиск…')}</p>
  {:else}
   {#if results.studios?.length||results.studio!=null}
    {@const chosen=results.studios.findIndex(s=>s.name===results.studio)}
    <div class="line results-controls">
     <select aria-label={tr('Studio','Студия')} value={chosen<0&&results.studio!=null?-2:chosen} onchange={e=>edit('studio',+e.currentTarget.value)}>
      <option value={-1}>{tr('All studios','Все студии')} · {results.studios.length}</option>
      {#if chosen<0&&results.studio!=null}<option value={-2} disabled>{results.studio||tr('Other','Другие')} · 0</option>{/if}
      {#each results.studios as s,i}<option value={i}>{s.name||tr('Other','Другие')} · {s.count}</option>{/each}
     </select>
     <select aria-label={tr('Sort results','Сортировка результатов')} value={results.order} onchange={e=>edit('order',e.currentTarget.value)}>
      <option value="mix">{tr('Mix studios','Вперемешку')}</option>
      <option value="studio">{tr('By studio','По студиям')}</option>
      <option value="title">{tr('Name A–Z','По названию')}</option>
      {#if route.mode}<option value="hits">{tr('Most matches','Больше совпадений')}</option>{/if}
     </select>
     {#if results.total>48}
      <label>{tr('Page','Страница')}
       <input type="number" min="1" max={Math.ceil(results.total/48)} value={results.start/48+1}
        onchange={e=>edit('page',48*(Math.min(Math.ceil(results.total/48),Math.max(1,Math.floor(+e.currentTarget.value)))-1))}/>
       / {Math.ceil(results.total/48)}
      </label>
     {/if}
    </div>
   {/if}
   {#if results.offline}<p class="offline">{tr('Photos on disconnected volumes','Фото на отключённых дисках')} · {results.offline}</p>{/if}
   {#if !results.total&&!results.offline}<p>{tr('No matches. Try removing a filter.','Совпадений нет. Попробуйте убрать одно из условий.')}</p>{/if}
   <div class="hits">
    {#each results.rows as r,i (route.generation+'-'+(results.start+i))}
     {@const index=results.start+i}
     <button onclick={()=>edit('open',index)} title={r.title}>
      <div class="preview">
       <img loading="lazy" src={'loupe-art://result/'+route.generation+'/'+index} alt="" onerror={e=>{e.currentTarget.hidden=true;e.currentTarget.style.display='none'}}/>
       <span>{tr('Preview unavailable','Нет эскиза')}</span>
      </div>
      <b>{r.title}</b>
      {#if r.studio}<small class="origin">{r.studio}</small>{/if}
      {#if route.mode}<small>{tr('Photos','Фото')} · {r.count}{route.mode===2&&r.count>1?' → '+r.last:''}</small>{/if}
     </button>
    {/each}
   </div>
   {#if results.total>48}
    <div class="line">
     <button disabled={!results.start} onclick={()=>edit('page',results.start-48)}>‹ {tr('Previous','Назад')}</button>
     {results.start+1}–{results.start+results.rows.length} / {results.total}
     <button disabled={results.start+48>=results.total} onclick={()=>edit('page',results.start+48)}>{tr('Next','Далее')} ›</button>
    </div>
   {/if}
  {/if}
 </section>
</div>
<style>
 .filters{display:grid;grid-template-columns:clamp(205px,26vw,310px) 1fr;gap:22px}
 aside{position:sticky;top:0;height:calc(100vh - 6px);display:flex;flex-direction:column;gap:10px;padding-right:14px;border-right:1px solid #ffffff17}
 h2{font-size:18px;margin:4px 0}
 .line{display:flex;align-items:center;flex-wrap:wrap;gap:7px;margin-bottom:13px}
 h2,.show{margin-right:auto}
 input[type=search],button,select{font:inherit;padding:7px 10px;border-radius:8px;background:#24262e;color:inherit;border:0;max-width:100%}
 .options{overflow:auto}
 .options button{display:flex;align-items:center;justify-content:space-between;width:100%;gap:5px;background:none}
 .options button:hover{background:#232b34}
 .options span:first-child{overflow-wrap:anywhere}
 .options span:last-child{white-space:nowrap;color:var(--mint)}
 small,p{display:block;font-size:12px;color:var(--sub);line-height:1.5}
 .offline{color:#ffcb93}
 .chip,button[aria-pressed=true]{background:#234249;color:var(--mint)}
 .show{margin:0 0 0 auto;background:var(--mint);color:#102228;font-weight:600}
 .show:hover{color:#102228;background:#affaee}
 .hits{display:grid;grid-template-columns:repeat(auto-fill,minmax(min(100%,var(--size)),1fr));gap:18px 12px;margin-bottom:18px}
 .hits button{background:none;padding:0;min-width:0;align-self:start}
 .preview{aspect-ratio:1.1;position:relative;display:grid;place-items:center;background:#222630;border-radius:10px;margin-bottom:6px;overflow:hidden;color:var(--sub)}
 .preview img{position:absolute;inset:0}
 .preview img[hidden],.preview img:not([hidden])+span{display:none}
 .hits button:hover .preview{outline:2px solid var(--mint)}
 b{display:block;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
 section{min-width:0}
 @media(max-width:570px){.filters{grid-template-columns:1fr}aside{position:static;height:35vh;border:0}}
 .condition,.tabs{display:flex;align-items:center;gap:3px}
 .tabs{flex-wrap:wrap}.tabs button{flex:auto;text-align:center;padding:5px 7px;font-size:12px}
 .condition select{max-width:140px}
 .results-controls{position:sticky;top:0;background:var(--ink);z-index:1;padding:8px 0}
 .results-controls select{max-width:min(100%,240px)}
 .results-controls input{width:62px;border-radius:5px;border:none;padding:5px}
 .origin{color:var(--mint);white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
</style>
