// Slice matching frames without expanding the entire library into DOM rows.
export function pageOfStudios(groups, offset, limit, photos) {
 const page=[]
 for(const group of groups){
  const items=[]
  for(const set of group.items){
   const count=photos?set.hits:1
   if(offset>=count){offset-=count;continue}
   for(let i=offset;i<count&&limit>0;i++,limit--)items.push({set,index:i})
   offset=0
   if(!limit)break
  }
  if(items.length)page.push({name:group.name,items})
  if(!limit)break
 }
 return page
}

const collator=new Intl.Collator(undefined,{numeric:true,sensitivity:'base'})
const newest=(a,b)=>b.year-a.year||b.month-a.month||b.day-a.day||b.id-a.id

export function studiosFor(albums) {
 const groups=new Map()
 for(const set of albums) {
  let group=groups.get(set.studio)
  if(!group){
   group={name:set.studio,items:[],frames:0}
   groups.set(group.name,group)
  }
  group.items.push(set)
  group.frames+=set.hits
 }
 return Array.from(groups.values()).sort((a,b)=>collator.compare(a.name,b.name))
}

// Find the number of complete rounds before this page. Skip whole sets
// within each studio, keeping only one cursor per studio and one page of frames.
function mixedPage(groups,offset,limit,photos) {
 const size=g=>photos?g.frames:g.items.length
 const used=n=>groups.reduce((sum,g)=>sum+Math.min(n,size(g)),0)
 let low=0,high=offset+1
 while(low+1<high){
  const mid=Math.floor((low+high)/2)
  if(used(mid)<=offset)low=mid
  else high=mid
 }
 offset-=used(low)
 const count=s=>photos?s.hits:1
 const cursors=[]
 for(const group of groups){
  if(size(group)<=low)continue
  let index=low,position=0
  while(index>=count(group.items[position]))index-=count(group.items[position++])
  cursors.push({sets:group.items,index,position})
 }
 const items=[]
 let active=cursors
 while(active.length&&items.length<limit){
  const next=[]
  for(const c of active){
   const set=c.sets[c.position]
   if(offset>0)offset--
   else items.push({set,index:c.index})
   if(items.length===limit)break
   if(++c.index===count(set)){c.index=0;c.position++}
   if(c.position<c.sets.length)next.push(c)
  }
  active=next
 }
 return items
}

// The component derives this function only when the groups or sort order change.
export function topicPager(groups,order) {
 if(order==='studio')return (offset,limit,photos)=>pageOfStudios(groups,offset,limit,photos)
 const sets=groups.flatMap(g=>g.items)
 const compare={
  oldest:(a,b)=>Number(!a.year)-Number(!b.year)||newest(b,a),
  title:(a,b)=>collator.compare(a.name,b.name)||newest(a,b),
  hits:(a,b)=>b.hits-a.hits||newest(a,b)
 }[order]??newest
 sets.sort(compare)
 if(order==='mix'){
  const ranked=studiosFor(sets).sort((a,b)=>newest(a.items[0],b.items[0]))
  return (offset,limit,photos)=>{
   const items=mixedPage(ranked,offset,limit,photos)
   return items.length?[{name:null,items}]:[]
  }
 }
 const ranked=[{name:null,items:sets}]
 return (offset,limit,photos)=>pageOfStudios(ranked,offset,limit,photos)
}
