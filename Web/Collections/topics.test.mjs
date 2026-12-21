import assert from 'node:assert/strict'
import {pageOfStudios} from './topics.mjs'
const groups=[{name:'One',items:[{id:1,hits:50},{id:2,hits:1}]},{name:'Two',items:[{id:3,hits:1000}]}]
const page=pageOfStudios(groups,48,5,true)
assert.deepEqual(page.map(g=>g.items.map(x=>[x.set.id,x.index])),[[[1,48],[1,49],[2,0]],[[3,0],[3,1]]])
assert.deepEqual(pageOfStudios(groups,1,2,false).map(g=>g.items[0].set.id),[2,3])
assert.deepEqual(pageOfStudios(groups,1051,48,true),[])
