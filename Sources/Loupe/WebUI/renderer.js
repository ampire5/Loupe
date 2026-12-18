// AppKit owns navigation for all surfaces in the native shell.
(() => {
    if (window.pilot.folderSidebar) return
    const sheet = document.createElement('style')
    sheet.textContent = '#sidebar, #sideTongue, #fileView > header {display:none !important}'
    document.head.append(sheet)
    window.pilot.previewWidth = sizes => syncSizes(sizes)
    window.pilot.folderSidebar = ({gen}) => {
        if (gen < model.gen || parked) return
        window.pilot.park({gen, retain:false})
        window.startUI?.hide()
    }
    document.addEventListener('keydown', event => {
        if (!['/', '?'].includes(event.key) || event.metaKey || event.ctrlKey || event.altKey ||
            event.target.isContentEditable || event.target.closest('input, textarea, select')) return
        event.preventDefault()
        event.stopImmediatePropagation()
        sideEmit('focusNative', {global:event.key === '?'})
    }, true)
})()
