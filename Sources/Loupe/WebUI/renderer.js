(() => {
 if (window.folderScene) return
 const P=window.pilot, original=render, reset=P.reset, reveal=P.reveal, start=P.start
 const call=(op,data={})=>send({op,gen:model.gen,...data})
 let previous='', restore=false, moved=false, fallback=false, mounted=false, serial=0
 const siblings=document.createElement('div')
 siblings.className='seg'
 for(const [step,title] of [[-1,'Previous folder'],[1,'Next folder']]){
   const b=document.createElement('button')
   b.title=title;b.ariaLabel=title;b.type='button'
   b.textContent=step<0?'‹':'›';b.style.cssText='font-size:18px;min-width:28px;padding:0 7px'
   b.onclick=()=>call('neighbor56',{step})
   siblings.append(b)
 }
 siblings.hidden=true
 byID('title').before(siblings)
 const folder=()=>model.surface==='folder' && model.total>0 && !fallback && !byID('fileView').hidden
 function detach(){
   ++serial
   previous=''
   if(mounted)call('nativeOff').catch(()=>{})
   mounted=false
 }
 function clear(){
   queuedRange=null;rangeKey=''
   for(const v of cards.values()){v.img.removeAttribute('src');v.card.remove()}
   cards.clear();items.clear();wanted.clear()
 }
 function scene(){
   frameRequest=0
   if(parked)return
   if(mounted && !fallback && model.surface==='folder' && model.total===0 && model.waiting){
      // The native viewport drops the frozen frame after its short hold.
      return original()
   }
   if(!folder()){detach();return original()}
   if(!mounted){clear();mounted=true;restore=true}
   if(layoutDirty)layout()
   const v=viewport.getBoundingClientRect(),p=photoLayout,f=folderLayout
   if(v.width<=1||v.height<=1)return
   const captions=byID('captions').checked,meta=byID('metadata').checked
   const extra=captions&&!meta?17:0
   const inset=folded?0:Math.ceil(model.folders/f.columns)*extra
   const args={box:[v.x,v.y,v.width,v.height],gen:model.gen,folded,
    g:[p.columns,p.width,p.media,p.row,f.columns,f.width,f.media,f.row+extra,grid.offsetLeft,grid.offsetTop,photosY+inset,viewport.scrollHeight+inset],
    captions,meta,square,photoOverlay:!!p.overlay,folderOverlay:!!f.overlay}
   const key=JSON.stringify(args)
   if(key===previous&&!restore&&!moved)return
   previous=key
   const ticket=++serial
   const y=viewport.scrollTop
   const data={...args,restore,changed:moved,y}
   restore=moved=false
   call('native55',data).catch(()=>false).then(ok=>{
      if(ok||ticket!==serial||parked||model.gen!==data.gen)return
      fallback=true;detach();schedule()
   })
 }
 render=scene
 P.reset=function(next){
   if(next.gen<model.gen)return
   moved=moved||!!next.changed||next.place!==model.place
   if(moved||next.gen!==model.gen)fallback=false
   restore=!!(moved||next.restore)
   ++serial;previous=''
   reset.apply(this,arguments)
   siblings.hidden=model.surface!=='folder'
   schedule()
 }
 if(start)P.start=function(){detach();return start.apply(this,arguments)}
 P.reveal=function(){reveal.apply(this,arguments);if(folder()){restore=true;schedule()}}
 P.sceneStatus=function(update){
   if(!mounted||update.gen!==model.gen)return
   stats={...stats,...update}
   updateStatus()
   byID('jump').textContent=update.atPhotos?'To folders ↑':'To '+itemsName+' ↓  '+(model.total-model.folders)
 }
 byID('jump').addEventListener('click',e=>{
   if(!mounted)return
   e.stopImmediatePropagation();call('sceneJump')
 },true)
 window.zoomDestination=key=>mounted?call('nativeDestination',{key}):null
 new ResizeObserver(()=>{if(folder())schedule()}).observe(viewport)
 window.folderScene={active:()=>mounted}
 schedule()
})()
