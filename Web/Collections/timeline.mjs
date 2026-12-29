// Only the drawn span crosses a single missing frame. Selection uses the raw hits.
export function spans(row) {
  const out = []
  const bridge = row.group === 'stories'
  row.hits.forEach((index, i) => {
    const weak = (row.scores?.[i] ?? 1) < .75
    const last = out.at(-1)
    if (last && index === last.end && last.weak === weak) last.end++
    else {
      if (bridge && last && index === last.end + 1)
        out.push({start:last.end,end:index,bridge:true})
      out.push({start:index,end:index+1,weak})
    }
  })
  return out
}

export function nearest(hits, target) {
  let lo=0, hi=hits.length
  while(lo<hi) {
    const mid=(lo+hi)>>1
    if(hits[mid]<target) lo=mid+1
    else hi=mid
  }
  return lo===0 ? hits[0] : lo===hits.length || target-hits[lo-1]<=hits[lo]-target ? hits[lo-1] : hits[lo]
}

export function peopleCounts(rows) {
  const values=new Map()
  for(const row of rows) {
    const count=Number(/^visible:(\d+)$/.exec(row.key)?.[1])
    if(!count) continue
    for(const i of row.hits) values.set(i,Math.max(count,values.get(i)??0))
  }
  const hits=[...values.keys()].sort((a,b)=>a-b)
  const runs=[]
  for(const i of hits) {
    const last=runs.at(-1), count=values.get(i)
    if(last?.end===i && last.count===count) last.end++
    else runs.push({start:i,end:i+1,count})
  }
  return {key:'visible',hits,runs,values}
}
