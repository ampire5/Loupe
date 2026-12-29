import assert from 'node:assert/strict'
import {spans,nearest,peopleCounts} from './timeline.mjs'
const genre={group:'stories',hits:[0,1,3,6],scores:[1,.6,.9,.9]}
assert.equal(spans(genre).filter(r=>r.bridge).length,1)
assert.equal(spans(genre)[1].weak,true)
assert.equal(spans({...genre,group:'events'}).length,4)
assert.equal(nearest(genre.hits,2),1)
assert.equal(nearest(genre.hits,5),6)
assert.equal(nearest(genre.hits,8),6)
assert.deepEqual(genre.hits,[0,1,3,6])
const counts=peopleCounts([{key:'visible:2',hits:[2,5]},{key:'visible:1',hits:[0,1,2]},{key:'count:other:3',hits:[4]}])
assert.deepEqual(counts.runs,[{start:0,end:2,count:1},{start:2,end:3,count:2},{start:5,end:6,count:2}])
