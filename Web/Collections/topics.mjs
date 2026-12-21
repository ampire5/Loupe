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
