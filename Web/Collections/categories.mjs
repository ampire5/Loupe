// Keep a single card for a family. Its numbered variants remain real topics
// with their own photo counts and can be used directly as filter conditions.
export function category(t) {
 if (t.family || ['objects','counts'].includes(t.group)) return 'objects'
 if (['people','cast','lab'].includes(t.group)) return t.group
 return 'stories'
}

export function directoryTags(labels) {
 const keys=new Set(labels.map(t=>t.key))
 const aliases=new Map()
 for(const t of labels)if(t.family&&t.key!==t.family){
  if(!aliases.has(t.family))aliases.set(t.family,[])
  aliases.get(t.family).push(t.name,...(t.aliases??[]))
 }
 return labels.filter(t=>!['cast','lab'].includes(t.group)&&
   (!t.family||t.family===t.key||!keys.has(t.family)))
   .map(t=>({...t,aliases:[...(t.aliases??[]),...(aliases.get(t.key)??[])].filter(Boolean),group:t.group==='events'?'events':category(t)}))
   .sort((a,b)=>b.count-a.count)
}

export function matchLabel(t,q) {
 const words=q.toLowerCase().trim().split(/\s+/)
 return words.every(word=>[t.name,...(t.aliases??[])].some(name=>name.toLowerCase().includes(word)))
}

export function variants(labels,key) {
 const family=labels.find(t=>t.key===key)?.family
 if(!family)return []
 const rows=labels.filter(t=>t.family===family)
 return rows.sort((a,b)=>a.key===family?-1:b.key===family?1:a.key.localeCompare(b.key,undefined,{numeric:true}))
}

export function directoryOrder(mode) {
 return (a,b)=>{
  if(mode==='name')return a.name.localeCompare(b.name)
  if(mode==='attention'){
   const priority=(b.attention??0)-(a.attention??0)
   if(priority)return priority
  }
  return b.count-a.count
 }
}
