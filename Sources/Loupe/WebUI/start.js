(() => {
    'use strict';
    const root = document.getElementById('startPage');
    const files = document.getElementById('fileView');
    const categoryList = root.querySelector('#startCategories');
    const panelList = root.querySelector('#startPanels');
    const size = root.querySelector('#startSize');
    const categories = [
        ['continue', 'Continue', 'new'], ['files', 'Files', 'folder'],
        ['recent', 'Recent', 'clock'], ['favorites', 'Favorites', 'star'], ['tools', 'Tools', 'tools']
    ];
    const paths = {
        new: 'M4 5h16v14H4z M9 12h6 M12 9v6',
        folder: 'M3 19V5h7l2 3h9v11H3Z M3 10h18',
        add: 'M3 19V5h7l2 3h9v11H3Z M9 13h6 M12 10v6',
        clock: 'M21 12a9 9 0 1 1-18 0 9 9 0 1 1 18 0Z M12 7v5l3 2',
        star: 'm12 3 2.7 5.5 6.1.9-4.4 4.3 1 6.1-5.4-2.9-5.4 2.9 1-6.1-4.4-4.3 6.1-.9Z',
        tools: 'M3 4h7v7H3z M14 4h7v7h-7z M3 15h7v5H3z M14 15h7v5h-7z',
        compare: 'M3 5h18v14H3z M12 5v14 M5 15l3-4 2 3 M14 15l3-4 2 3',
        web: 'M3 4h15v12H3z M5 13l4-4 3 3 M21 16a3 3 0 1 1-6 0 3 3 0 1 1 6 0Z M20 18l2 3',
        sessions: 'M4 5h12v10H4z M8 19h12V9'
    };
    const colors = {new:'#a7d2ff', folder:'#88c2ff', clock:'#ffb779', star:'#ffb779', tools:'#c4a3ff', web:'#c4a3ff', compare:'#89dec4', sessions:'#a7d2ff'};
    const panels = new Map();
    const tabs = new Map();
    const pictures = new Map();
    const covers = new Map();
    const offsets = new Map();
    let data = null;
    let active = 'continue';
    let selected = -1;
    let savedFocus = null;

    function send(action, i = -1) {
        if (root.hidden || !data) return;
        return window.webkit?.messageHandlers?.[document.body.dataset.bridgeName]?.postMessage({op: 'start', gen: data.gen, action, i});
    }

    function icon(kind) {
        const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
        const path = document.createElementNS(svg.namespaceURI, 'path');
        svg.setAttribute('viewBox', '0 0 24 24');
        svg.setAttribute('aria-hidden', 'true');
        svg.setAttribute('fill', 'none');
        svg.setAttribute('stroke', 'currentColor');
        svg.setAttribute('stroke-width', '1.65');
        svg.setAttribute('stroke-linejoin', 'round');
        svg.setAttribute('stroke-linecap', 'round');
        if (colors[kind]) svg.style.setProperty('--start-icon', colors[kind]);
        path.setAttribute('d', paths[kind]);
        svg.append(path);
        return svg;
    }

    function make(tag, className = '', label = '') {
        const element = document.createElement(tag);
        if (className) element.className = className;
        if (label) element.textContent = label;
        if (tag === 'button') element.type = 'button';
        return element;
    }

    function updateCover(cover, i) {
        const sources = [...(pictures.get(i) ?? []).entries()].sort(([a], [b]) => a - b);
        for (const [part, src] of sources) {
            let img = cover.querySelector('img[data-part="' + part + '"]');
            if (!img) {
                img = make('img');
                img.dataset.part = part;
                img.alt = '';
                img.decoding = 'async';
                img.loading = 'eager';
                img.hidden = true;
                img.onload = () => {
                    img.hidden = false;
                    cover.dataset.count = cover.querySelectorAll('img:not([hidden])').length;
                    cover.lastElementChild.setAttribute('hidden', '');
                };
                const next = [...cover.querySelectorAll('img')].find(other => Number(other.dataset.part) > part);
                cover.insertBefore(img, next ?? cover.lastElementChild);
            }
            if (img.getAttribute('src') !== src) img.src = src;
        }
        const loaded = cover.querySelectorAll('img:not([hidden])').length;
        cover.dataset.count = loaded;
        cover.lastElementChild.toggleAttribute('hidden', loaded > 0);
    }

    function card({title, detail}, i) {
        const button = make('button', 'startCard');
        button.title = [title, detail].filter(Boolean).join(' · ');
        button.dataset.i = i;
        button.setAttribute('aria-pressed', String(i === selected));
        const cover = make('span', 'startCover');
        const placeholder = icon('folder');
        placeholder.classList.add('startCoverIcon');
        cover.append(placeholder);
        if (!covers.has(i)) covers.set(i, []);
        covers.get(i).push(cover);
        updateCover(cover, i);
        button.append(cover, make('strong', '', title), make('small', '', detail));
        const open = event => send(event.metaKey ? 'newTab' : 'open', i);
        button.onclick = event => {
            if (event.detail === 0) { open(event); return; }
            selected = i;
            for (const other of panelList.querySelectorAll('.startCard[aria-pressed=true], .startCard[data-i="' + i + '"]')) {
                other.setAttribute('aria-pressed', String(other.dataset.i === String(i)));
            }
        };
        button.ondblclick = open;
        button.oncontextmenu = event => {
            event.preventDefault();
            if (root.hidden || !data) return;
            window.webkit.messageHandlers[document.body.dataset.bridgeName].postMessage({op:'start', gen:data.gen, action:'menu',
                i, x:event.clientX, y:event.clientY});
        };
        button.onauxclick = event => {
            if (event.button !== 1) return;
            event.preventDefault();
            send('newTab', i);
        };
        return button;
    }

    function route(title, glyph, action, i = -1, detail = '') {
        const button = make('button', 'startRoute');
        const label = make('span');
        label.append(make('strong', '', title));
        if (detail) label.append(make('small', '', detail));
        button.append(icon(glyph), label);
        button.onclick = () => send(action, i);
        return button;
    }

    function renderPanel(id) {
        const panel = panels.get(id);
        if (panel.childNodes.length || !data) return;
        const heading = make('div', 'startGroup');
        const titles = {continue: 'Continue Viewing', files: 'Files', recent: 'Recent', favorites: 'Favorites', tools: 'Tools'};
        const links = {continue: ['All Recent ›', 'recent'], recent: ['All Recent ›', 'recent'], files: ['Browse Files ›', 'files'], favorites: ['All Favorites ›', 'favorites']};
        heading.append(make('h2', '', titles[id]));
        if (links[id]) {
            const [text, action] = links[id];
            const button = make('button', 'startLink', text);
            button.onclick = () => id === 'continue' ? selectCategory('recent') : send(action);
            heading.append(button);
        }
        panel.append(heading);
        if (id === 'continue' || id === 'recent') {
            if (!data.entries.length) {
                panel.append(make('p', 'startEmpty', 'Open a folder to start browsing. Your recent collections will appear here.'));
                return;
            }
            const grid = make('div', 'startGrid');
            data.entries.slice(0, id === 'continue' ? 12 : 24).forEach((entry, i) => grid.append(card(entry, i)));
            panel.append(grid);
        } else {
            const list = make('div', 'startActions');
            if (id === 'tools') {
                list.append(route('Web Images', 'web', 'webImages', -1, 'Find images online'),
                            route('Compare', 'compare', 'compare', -1, 'Choose two photos'),
                            route('Sessions', 'sessions', 'sessions', -1, 'Manage saved tabs'));
            } else {
                const favorites = id === 'favorites';
                const items = favorites ? data.favorites : data.places;
                items.forEach((title, i) => list.append(route(title, favorites ? 'star' : 'folder', favorites ? 'favorite' : 'place', i)));
                if (!items.length) panel.append(make('p', 'startEmpty', favorites ? 'No favorites yet.' : 'Open a folder to start browsing.'));
            }
            panel.append(list);
        }
    }

    function selectCategory(id) {
        if (id !== active && !root.hidden) offsets.set(active, root.scrollTop);
        active = id;
        size.hidden = id !== 'continue' && id !== 'recent';
        renderPanel(id);
        for (const [key, tab] of tabs) {
            const visible = key === id;
            tab.setAttribute('aria-selected', String(visible));
            tab.tabIndex = visible ? 0 : -1;
            panels.get(key).hidden = !visible;
        }
        root.scrollTop = offsets.get(id) ?? 0;
    }

    for (const [id, label, glyph] of categories) {
        const tab = make('button', 'startCategory');
        const panel = make('section');
        tab.id = 'startCategory-' + id;
        panel.id = 'startPanel-' + id;
        tab.setAttribute('role', 'tab');
        tab.setAttribute('aria-controls', panel.id);
        tab.append(icon(glyph), label);
        tab.onclick = () => { if (id !== active) selectCategory(id); };
        panel.setAttribute('role', 'tabpanel');
        panel.setAttribute('aria-labelledby', tab.id);
        panel.tabIndex = 0;
        tabs.set(id, tab);
        panels.set(id, panel);
        categoryList.append(tab);
        panelList.append(panel);
    }

    categoryList.addEventListener('keydown', event => {
        const index = categories.findIndex(([id]) => id === active);
        const delta = {ArrowLeft: -1, ArrowRight: 1, Home: 0, End: 0}[event.key];
        if (delta === undefined) return;
        event.preventDefault();
        const target = event.key === 'Home' ? 0 : event.key === 'End' ? categories.length - 1
            : (index + delta + categories.length) % categories.length;
        const [id] = categories[target];
        if (id !== active) selectCategory(id);
        tabs.get(id).focus();
    });

    function applySize(value) {
        size.value = value;
        const width = size.valueAsNumber;
        const cssWidth = width + 'px';
        if (root.style.getPropertyValue('--start-size') === cssWidth) return;
        const edge = root.getBoundingClientRect().top;
        const anchor = !root.hidden && root.scrollTop > 0
            ? Array.from(panels.get(active).querySelectorAll('.startCard')).find(card => card.getBoundingClientRect().bottom > edge)
            : null;
        const y = anchor?.getBoundingClientRect().top;
        root.style.setProperty('--start-size', cssWidth);
        root.style.setProperty('--start-size-scale', width / 150);
        if (anchor) root.scrollTop += anchor.getBoundingClientRect().top - y;
    }
    size.addEventListener('input', () => applySize(size.valueAsNumber));
    size.addEventListener('change', () => {
        window.webkit?.messageHandlers?.[document.body.dataset.bridgeName]?.postMessage({op: 'size', surface: 'start', value: size.valueAsNumber});
    });

    const pick = root.querySelector('#startPick');
    pick.prepend(icon('add'));
    pick.onclick = () => send('chooseFolder');

    document.addEventListener('keydown', event => {
        if (root.hidden || event.defaultPrevented || event.isComposing || event.metaKey || event.shiftKey || event.ctrlKey || event.altKey) return;
        if (event.target instanceof Element && (event.target.closest('input, textarea, select') || event.target.isContentEditable)) return;
        if (event.code !== 'KeyT' && event.key.toLowerCase() !== 't') return;
        event.preventDefault();
        if (!event.repeat) send('overview');
    });

    window.startUI = {
        show(value) {
            const wasHidden = root.hidden;
            const wasFileFocus = files.contains(document.activeElement);
            const changed = !data || value.gen !== data.gen;
            const rootsOnly = changed && data && value.keepCards;
            if (rootsOnly) {
                data = value;
                for (const id of ['favorites','files']) panels.get(id).replaceChildren();
                if (active === 'favorites' || active === 'files') renderPanel(active);
            }
            if (changed && !rootsOnly) {
                if (!wasHidden) offsets.set(active, root.scrollTop);
                data = value;
                selected = -1;
                savedFocus = null;
                covers.clear();
                pictures.clear();
                for (const panel of panels.values()) panel.replaceChildren();
            }
            if (Number.isFinite(value.size) && (wasHidden || changed || document.activeElement !== size)) {
                applySize(value.size);
            }
            files.hidden = true;
            root.hidden = false;
            if (wasHidden || changed) selectCategory(active);
            if (wasHidden && savedFocus?.isConnected) savedFocus.focus({preventScroll: true});
            else if (wasFileFocus) tabs.get(active).focus({preventScroll: true});
        },
        hide() {
            if (!root.hidden) {
                offsets.set(active, root.scrollTop);
                savedFocus = root.contains(document.activeElement) ? document.activeElement : null;
            }
            root.hidden = true;
            files.hidden = false;
        },
        clear() {
            if (!data) return;
            offsets.set(active, root.scrollTop);
            data = null;
            selected = -1;
            savedFocus = null;
            covers.clear();
            pictures.clear();
            for (const panel of panels.values()) panel.replaceChildren();
        },
        image({gen, i, part, src}) {
            if (!data || gen !== data.gen || !Number.isInteger(i) || i < 0 || i >= Math.min(24, data.entries.length)
                || !Number.isInteger(part) || part < 0 || part > 2 || typeof src !== 'string' || !src.startsWith('home-window://')) return;
            if (!pictures.has(i)) pictures.set(i, new Map());
            pictures.get(i).set(part, src);
            for (const cover of covers.get(i) ?? []) updateCover(cover, i);
        }
    };
})();
