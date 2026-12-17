(() => {
 if (window.folderScene) return
 const P=window.pilot, original=render, reset=P.reset, start=P.start, originalLayout=layout
 const call=(op,data={})=>send({op,gen:model.gen,...data})
 let previous='', fallback=false, mounted=false, serial=0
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
 // Only the surrounding shell participates in DOM layout. Native scrolling,
 // restoration and visible card positions are independent of the DOM scroll area.
 layout=function(){
   if(!folder())return originalLayout()
   layoutDirty=false
   anchor=-1
 }
 function scene(){
   frameRequest=0
   if(parked)return
   if(mounted && model.surface==='folder' && !model.total && model.waiting)return
   if(!folder()){detach();return original()}
   if(!mounted){
     clear()
     mounted=true
     grid.style.height='0px'
     byID('photoStart').hidden=true
   }
   layoutDirty=false
   const v=viewport.getBoundingClientRect()
   if(v.width<=1||v.height<=1)return
   const args={box:[v.x,v.y,v.width,v.height],gen:model.gen,place:model.place}
   if(adjustingSize)args.live=[byID('size').valueAsNumber,byID('folderSize').valueAsNumber,
     Number(byID('linkSize').getAttribute('aria-pressed')==='true')]
   const key=JSON.stringify(args)
   if(key===previous)return
   previous=key
   const ticket=++serial
   call('folderViewport',args).catch(()=>false).then(ok=>{
      if(ok!==false||ticket!==serial||parked||model.gen!==args.gen)return
      fallback=true;detach();layoutDirty=true;schedule()
   })
 }
 render=scene
 P.reset=function(next){
   if(next.gen<model.gen)return
   if(next.changed||next.place!==model.place||next.gen!==model.gen)fallback=false
   ++serial;previous=''
   reset.apply(this,arguments)
   siblings.hidden=model.surface!=='folder'
   schedule()
 }
 if(start)P.start=function(){detach();return start.apply(this,arguments)}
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

 new ResizeObserver(()=>{if(folder())schedule()}).observe(viewport)
 window.folderScene={active:()=>mounted}
 schedule()
})()
