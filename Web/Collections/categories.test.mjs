import assert from 'node:assert/strict'
import {category,directoryTags,matchLabel,variants} from './categories.mjs'
const family='object:cat'
const tags=[
 {key:'count:cat:2',group:'counts',family,count:3},
 {key:'event:walk',group:'events',count:2},
 {key:'count:cat:1',group:'counts',family,count:8},
 {key:family,group:'objects',family,count:11,name:'Cat',aliases:['Кошка']},
 {key:'garden',group:'themes',count:1}
]
assert.deepEqual(directoryTags(tags).map(t=>t.key),[family,'event:walk','garden'])
assert.deepEqual(tags.map(category),['objects','stories','objects','objects','stories'])
assert.deepEqual(variants(tags,'count:cat:2').map(t=>t.key),[family,'count:cat:1','count:cat:2'])
assert.ok(matchLabel(tags[3],'кош'))
assert.equal(matchLabel(tags[3],'dog'),false)
