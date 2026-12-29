import {mount} from 'svelte'
import App from './App.svelte'
import WebResults from './WebResults.svelte'
mount(document.body.dataset.page==='images'?WebResults:App,{target:document.body})
