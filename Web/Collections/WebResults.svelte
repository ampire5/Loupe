<script>
 import {onDestroy} from 'svelte'
 let data=$state.raw(null), items=$state.raw([]), shape=$state('All'), source=$state(''), offset=$state(0)
 const post=(action,value)=>window.webkit.messageHandlers.collection.postMessage({action,value})
 const limit=120
 const sizes=[100,155,240,360,640]
 const shapes=['All','Landscape','Portrait','Square']
 let hosts=$derived([...new Set(items.map(r=>r.host).filter(Boolean))].sort())
 let visible=$derived(items.filter(r=>(!source||r.host===source)&&(shape==='All'||r.shape===shape)))
 let filtered=$derived(shape!=='All'||!!source)
 function reset(){offset=0;window.scrollTo(0,0)}
 window.results=({rows,start,...options})=>{
  if(rows.length)items=items.slice(0,start).concat(rows.map((r,i)=>({...r,i:i+start,
    shape:!r.w||!r.h?'':r.w===r.h?'Square':r.w>r.h?'Landscape':'Portrait'})))
  data=options
 }
 let lastRequested=0
 const observer=new IntersectionObserver(entries=>{
  if(entries.some(e=>e.isIntersecting)&&items.length>lastRequested&&!filtered&&data.more&&!data.error&&!data.loading){
   lastRequested=items.length
   post('more')
  }
 },{rootMargin:'150px'})
 function watch(node){observer.observe(node);return {destroy(){observer.unobserve(node)}}}
 onDestroy(()=>{observer.disconnect();delete window.results})
</script>
{#if data}
 <header>
  <strong title={data.query}>{data.query}</strong>
  <span>{filtered?visible.length+' / ':''}{items.length} images</span>
  <div class="group">
   {#each shapes as option}
    <button aria-pressed={shape===option} onclick={()=>{shape=option;reset()}}>{option}</button>
   {/each}
  </div>
  <select aria-label="Filter loaded images by site" bind:value={source} onchange={reset}>
   <option value="">All sites</option>
   {#each hosts as host}<option value={host}>{host}</option>{/each}
  </select>
  <div class="group sizes">
   {#each sizes as size,i}
    <button aria-label={['Small','Medium','Large','Huge','Extra large'][i]} aria-pressed={data.size===size} onclick={()=>post('size',size)}>{['S','M','L','XL','XXL'][i]}</button>
   {/each}
  </div>
  <button aria-pressed={data.crop} onclick={()=>post('crop')}>Crop</button>
  <button aria-pressed={data.captions} onclick={()=>post('captions')}>Captions</button>
 </header>
 <main class:crop={data.crop} style:--size={data.size+'px'}>
  {#each visible.slice(offset,offset+limit) as r (r.i)}
   {@const title=r.title||r.host||'Image '+(r.i+1)}
   <button class="card" title={[title,r.host,r.engines.join(', ')].filter(Boolean).join('\n')} onclick={()=>post('open',r.i)}>
    <div class="art">
     <span>Open original</span>
     {#if r.preview}<img loading="lazy" decoding="async" src={'loupe-art://web/'+r.i} alt={title} onerror={e=>{e.currentTarget.hidden=true;e.currentTarget.style.display='none'}}/>{/if}
     {#if r.w&&r.h}<small>{r.w} × {r.h}</small>{/if}
    </div>
    {#if data.captions}
     <b>{title}</b>
     <span>{r.host}{r.engines.length?' · '+r.engines.join(', '):''}</span>
    {/if}
   </button>
  {/each}
 </main>
 <footer>
  {#if offset}<button onclick={()=>{offset-=limit;window.scrollTo(0,0)}}>‹ Previous</button>{/if}
  {#if visible.length>limit}{offset+1}–{Math.min(offset+limit,visible.length)} of {visible.length}{/if}
  {#if offset+limit<visible.length}
   <button onclick={()=>{offset+=limit;window.scrollTo(0,0)}}>Next ›</button>
  {:else if data.loading}
   <span role="status">Loading images…</span>
  {:else if data.error}
   <p>{data.error}</p><button onclick={()=>post('retry')}>Retry</button>
  {:else}
   {#if !visible.length}
    {#if filtered}<p>No matching images on loaded pages.</p><button onclick={()=>{shape='All';source='';reset()}}>Clear filters</button>
    {:else}<p>{data.restricted?'No images at this resolution. Images without reported dimensions are hidden.':'No images found'}</p>{/if}
   {/if}
   {#if data.more}<button use:watch onclick={()=>post('more')}>Load more</button>{/if}
  {/if}
  {#each (data.error?[]:data.warnings) as warning}<p>{warning}</p>{/each}
 </footer>
{/if}
<style>
 :global(html){color-scheme:dark;background:#131418;font:13px -apple-system,sans-serif;user-select:none;--mint:#91dfe4}
 header,footer,.group{display:flex;align-items:center;gap:8px;flex-wrap:wrap}
 header{position:sticky;top:0;background:#131418;z-index:1;padding:12px 16px;border-bottom:1px solid #ffffff12}
 strong{max-width:26vw;font-size:16px}
 span,footer{color:#b2b5c0}
 .group{gap:0;background:#21242c;border-radius:8px;padding:2px}
 .sizes{margin-left:auto}
 button,select{cursor:pointer;font:inherit;color:inherit;background:#21242c;border:0;border-radius:6px;padding:5px 9px}
 select{max-width:175px}
 button:hover{color:var(--mint)}
 button[aria-pressed=true]{background:#29474e;color:var(--mint)}
 main{display:grid;grid-template-columns:repeat(auto-fill,minmax(min(100%,var(--size)),1fr));gap:18px 12px;padding:16px}
 .card{text-align:left;min-width:0;background:none;padding:0}
 .art{position:relative;aspect-ratio:1.22;display:grid;place-items:center;border-radius:10px;overflow:hidden;background:#1e2129}
 .card:hover .art{outline:2px solid var(--mint)}
 img{position:absolute;inset:0;width:100%;height:100%;background:#1e2129;object-fit:contain}
 .crop img{object-fit:cover}
 small{position:absolute;right:6px;bottom:6px;background:#0a101bdd;color:white;padding:3px 6px;border-radius:5px;font-variant-numeric:tabular-nums}
 b,strong,.card>span{display:block;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
 b{margin:7px 0 3px;font-weight:600}
 .card>span{font-size:12px}
 footer{justify-content:center;padding:10px 15px 30px}
 p{width:100%;text-align:center;user-select:text}
</style>
