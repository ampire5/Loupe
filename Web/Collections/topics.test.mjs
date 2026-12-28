import assert from 'node:assert/strict'
import {pageOfStudios} from './topics.mjs'
const groups=[{name:'One',items:[{id:1,hits:50},{id:2,hits:1}]},{name:'Two',items:[{id:3,hits:1000}]}]
const page=pageOfStudios(groups,48,5,true)
assert.deepEqual(page.map(g=>g.items.map(x=>[x.set.id,x.index])),[[[1,48],[1,49],[2,0]],[[3,0],[3,1]]])
assert.deepEqual(pageOfStudios(groups,1,2,false).map(g=>g.items[0].set.id),[2,3])
assert.deepEqual(pageOfStudios(groups,1051,48,true),[])

import {studiosFor,topicPager} from './topics.mjs'
const catalog=[
 {id:1,studio:'North',name:'Trip 10',hits:101,year:2025,month:3,day:2},
 {id:2,studio:'North',name:'Trip 2',hits:2,year:2024,month:4,day:3},
 {id:3,studio:'South',name:'Beach',hits:3,year:2023,month:5,day:1},
 {id:4,studio:'',name:'Unknown',hits:1,year:0,month:0,day:0}
]
const studios=studiosFor(catalog)
const pageIDs=(mode,photos=false,offset=0,size=48,groups=studios)=>topicPager(groups,mode)(offset,size,photos)
 .flatMap(g=>g.items.map(e=>[e.set.id,e.index]))
assert.deepEqual(pageIDs('mix',true,0,7),[[1,0],[3,0],[4,0],[1,1],[3,1],[1,2],[3,2]])
assert.deepEqual(pageIDs('mix',true,103,5),[[1,99],[1,100],[2,0],[2,1]])
assert.deepEqual(pageIDs('newest').map(x=>x[0]),[1,2,3,4])
assert.deepEqual(pageIDs('oldest').map(x=>x[0]),[3,2,1,4])
assert.deepEqual(pageIDs('hits').map(x=>x[0]),[1,3,2,4])
assert.deepEqual(pageIDs('title').map(x=>x[0]),[3,2,1,4])
assert.deepEqual(pageIDs('mix',true,0,48,studios.filter(g=>g.name==='South')),[[3,0],[3,1],[3,2]])
for(const order of ['mix','studio','newest','oldest','title','hits']){
 const page=topicPager(studios,order)
 const all=pageIDs(order,true,0,108)
 assert.equal(new Set(all.map(String)).size,107)
 for(const start of [0,1,2,3,48,96,106,107,108])
  assert.deepEqual(page(start,48,true).flatMap(g=>g.items.map(e=>[e.set.id,e.index])),all.slice(start,start+48))
}
