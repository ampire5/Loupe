// In local folders the page is just the sidebar. The native host owns the remaining space.
(() => {
    if (window.pilot.folderSidebar) return
    const sheet = document.createElement('style')
    sheet.textContent = `
        :root.folderSidebar, .folderSidebar body { background: transparent }
        .folderSidebar #sidebar { width: 100% }
        .folderSidebar #sidebar.overlay { width: calc(100% - 10px) }
        .folderSidebar #fileView, .folderSidebar #startPage { display: none !important }
    `
    document.head.append(sheet)
    const root = document.documentElement
    const originalResize = resizeSide, originalShow = showSide
    let previous = ''
    function report() {
        const state = sideWidth + ':' + sidePeeking
        if (state === previous) return
        previous = state
        sideEmit('panelSize', {width:sideWidth, peek:sidePeeking})
    }
    resizeSide = function(width, local) { originalResize(width, local); report() }
    showSide = function() { originalShow(); report() }
    for (const key of ['start','reset']) {
        const original = window.pilot[key]
        window.pilot[key] = function(...args) {
            root.classList.remove('folderSidebar')
            return original.apply(this, args)
        }
    }
    window.pilot.folderSidebar = ({gen, place}) => {
        if (gen < model.gen) return
        if (!root.classList.contains('folderSidebar') || parked) {
            window.pilot.park({gen, retain:false})
            root.classList.add('folderSidebar')
            window.startUI?.hide()
            byID('fileView').hidden = true
            previous = ''
        }
        model = {gen, place, surface:'folder', total:0, folders:0, selection:-1}
        sourceLabel('folder')
        parked = false
        showSide()
    }
})()
