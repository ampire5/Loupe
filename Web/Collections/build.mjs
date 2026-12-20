import {build} from 'vite'
import {svelte} from '@sveltejs/vite-plugin-svelte'
import {copyFileSync,readFileSync,writeFileSync} from 'node:fs'
await build({plugins:[svelte({emitCss:false})],build:{target:'safari17',lib:{entry:'main.js',formats:['iife'],name:'LoupeCollections',fileName:()=> 'app.js'}}})
copyFileSync('node_modules/svelte/LICENSE.md','dist/Svelte-LICENSE.txt')
// Keep the generated whitespace character list intact across whitespace-trimming editors.
const bundle = 'dist/app.js'
writeFileSync(bundle,readFileSync(bundle,'utf8').replaceAll('` \t\n','` \\t\n'))
