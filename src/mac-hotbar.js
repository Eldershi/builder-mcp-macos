import cobblestonePreview from './cobblestone-preview.js';

const cobblestone = 'minecraft:cobblestone';
const storageKey = path => 'buildermcp.hotbar:' + path;
const emptySlots = () => Array(9).fill(null);

function initialSlots() {
  const slots = emptySlots();
  slots[0] = {state: {name: cobblestone}};
  return slots;
}

function readSlots(path) {
  if (!path) return initialSlots();
  try {
    const stored = JSON.parse(localStorage.getItem(storageKey(path)));
    if (Array.isArray(stored)) return emptySlots().map((_, i) => {
      const item = stored[i];
      return typeof item?.state?.name === 'string' ? item : null;
    });
  } catch (error) { console.warn('读取建筑快捷栏失败', error); }
  return initialSlots();
}

export function createHotbar({blockFor, currentBrush, choose, thumbnail, locked, status, onError}) {
  const bar = document.getElementById('studio-hotbar');
  const palette = document.getElementById('palette');
  const slotsByTab = new WeakMap();
  let adding = false;
  let tab, entries, selected = -1, pointer, cancelClick = false, over;
  const buttons = emptySlots().map((_, i) => {
    const button = document.createElement('button');
    button.type = 'button';
    button.dataset.slot = String(i);
    button.setAttribute('aria-keyshortcuts', String(i + 1));
    button.addEventListener('click', () => {
      if (locked()) return;
      if (entries[i]) pick(i);

    });
    button.addEventListener('keydown', e => {
      if (!locked() && ['Backspace','Delete'].includes(e.key)) {
        e.preventDefault();
        e.stopPropagation();
        remove(i);
      }
    });
    bar.append(button);
    return button;
  });

  const add = document.createElement('button');
  add.type = 'button';
  add.id = 'hotbar-add';
  add.textContent = '+';
  add.title = '添加方块到快捷栏';
  add.setAttribute('aria-label',add.title);
  add.onclick = () => {
    if (locked() || !entries.includes(null)) return;
    if (cancelAdding()) return;
    adding = true;
    add.setAttribute('aria-pressed','true');
    document.documentElement.classList.remove('hide-library');
    document.getElementById('palette-search').focus();
    status('点选要加入快捷栏的方块');
  };
  bar.append(add);
  function cancelAdding() {
    const wasAdding = adding;
    adding=false; add.setAttribute('aria-pressed','false');
    return wasAdding;
  }
  function addFromPalette(entry) {
    if (!adding || locked()) return false;
    cancelAdding();
    const index=entries.indexOf(null);
    if(index>=0) assign(index,entry);
    return true;
  }
  function persist(project) {
    const path = project.file?.path, slots = slotsByTab.get(project);
    if (path && slots) {
      try { localStorage.setItem(storageKey(path), JSON.stringify(slots)); }
      catch (error) { onError(error); }
    }
  }
  function switchProject(project) {
    cancelAdding();
    tab = project;
    if (!slotsByTab.has(tab)) slotsByTab.set(tab, readSlots(tab.file?.path));
    entries = slotsByTab.get(tab);
    selected = -1;
    render();
  }
  function render() {
    if (!entries) return;
    entries.forEach((entry, i) => {
      const button = buttons[i], block = entry && blockFor(entry.state.name);
      button.hidden = !entry;
      button.style.order = String(entry?.order ?? i);
      delete button.dataset.preview;
      const hasDefaultPreview = entry?.state.name === cobblestone;
      const label = block?.label ?? (hasDefaultPreview ? '圆石' : entry?.state.name);
      button.setAttribute('aria-label', label ?? '空');
      button.title = label ?? '';
      button.replaceChildren();
      if (hasDefaultPreview) {
        button.dataset.preview = cobblestonePreview.split(',')[1];
        if (!block) {
          const image = new Image();
          image.alt = '';
          image.src = cobblestonePreview;
          button.append(image);
        }
      }
      if (block) button.prepend(thumbnail(entry.state, !Object.keys(entry.state.properties ?? {}).length, entry.entity, canvas => {
        if (!button.contains(canvas)) return;
        button.dataset.preview=canvas.toDataURL('image/png').split(',')[1];
        window.dispatchEvent(new Event('studio-hotbar-changed'));
      }));
      button.classList.toggle('unavailable', !!entry && !block && !hasDefaultPreview);
    });
    add.hidden = !entries.includes(null);
    add.style.order = String(Math.max(...entries.map((e,j)=>e?.order ?? j))+1);
    highlight();
  }
  function highlight() {
    buttons.forEach((button,i) => button.setAttribute('aria-pressed',String(i === selected)));
  }
  function forgetSelection() { selected = -1; highlight(); }
  function pick(i) {
    const entry = entries[i];
    if (!entry) { status('此快捷键还没有对应的方块'); return; }
    if (!blockFor(entry.state.name)) { status('当前资源包缺少 ' + entry.state.name); return; }
    choose(entry);
    selected = i;
    highlight();
    status(blockFor(entry.state.name).label);
  }
  function assign(i,entry,from) {
    cancelAdding();
    if (Number.isInteger(from)) {
      if (!entries[i]) return;
      const left=entries[from], right=entries[i];
      entries[i]={...left,order:right.order ?? i};
      entries[from]={...right,order:left.order ?? from};
    } else {
      const order = entries[i] ? (entries[i].order ?? i) : Math.max(-1,...entries.map((e,j)=>e ? e.order ?? j : -1))+1;
      entries[i]={...structuredClone(entry),order};
    }
    persist(tab); render(); pick(i);
  }
  function remove(i) {
    if (!entries[i]) return;
    entries[i] = null;
    if (i === selected) selected = -1;
    persist(tab); render(); status('已从快捷栏移出');
  }

  const menu = document.getElementById('hotbar-menu');
  const clear = document.getElementById('hotbar-remove');
  let targetSlot = -1;
  function openMenu(i) {
    if (locked()) return;
    targetSlot = i;
    clear.disabled = !entries[i];
    menu.showPopover({source:buttons[i]});
    const rect = buttons[i].getBoundingClientRect();
    menu.style.left = Math.max(6,Math.min(rect.left,innerWidth-menu.offsetWidth-6))+'px';
    menu.style.top = Math.max(6,rect.top-menu.offsetHeight-8)+'px';
  }
  bar.addEventListener('pointerdown', e => {
    if (e.button !== 2 && !(e.button === 0 && e.ctrlKey)) return;
    const button = e.target.closest('[data-slot]');
    if (button) { e.preventDefault(); openMenu(Number(button.dataset.slot)); }
  });
  bar.addEventListener('contextmenu', e => {
    const button = e.target.closest('[data-slot]');
    if (button) { e.preventDefault(); if (!menu.matches(':popover-open')) openMenu(Number(button.dataset.slot)); }
  });
  bar.addEventListener('keydown', e => {
    if (e.key === 'ContextMenu' || (e.shiftKey && e.key === 'F10')) {
      const button = e.target.closest('[data-slot]');
      if (button) { e.preventDefault(); openMenu(Number(button.dataset.slot)); }
    }
  });
  clear.onclick = () => { menu.hidePopover(); remove(targetSlot); };

  function start(e) {
    if (e.button !== 0 || e.ctrlKey || !e.isPrimary || e.pointerType === 'touch' || locked()) return;
    const source = e.target.closest('.tile[data-block],#studio-hotbar [data-slot]');
    if (!source) return;
    const from = source.hasAttribute('data-slot') ? Number(source.dataset.slot) : undefined;
    const name = source.dataset.block;
    const entry = Number.isInteger(from) ? entries[from] : currentBrush()?.state.name === name ? currentBrush() : {state:blockFor(name).state};
    if (entry) pointer = {id:e.pointerId,x:e.clientX,y:e.clientY,source,from,entry};
  }
  function finish() {
    if (pointer?.source.hasPointerCapture(pointer.id)) pointer.source.releasePointerCapture(pointer.id);
    pointer?.ghost?.remove(); over?.classList.remove('drop-target'); over = null; pointer = null;
  }
  palette.addEventListener('pointerdown',start); bar.addEventListener('pointerdown',start);
  document.addEventListener('pointermove', e => {
    if (!pointer || pointer.id !== e.pointerId) return;
    if (!pointer.ghost) {
      if (Math.hypot(e.clientX-pointer.x,e.clientY-pointer.y)<5) return;
      pointer.source.setPointerCapture(e.pointerId);
      const ghost = document.createElement('div');
      ghost.className = 'studio-block-drag'; ghost.textContent = blockFor(pointer.entry.state.name)?.label ?? pointer.entry.state.name;
      document.body.append(ghost); pointer.ghost=ghost;
    }
    pointer.ghost.style.transform = 'translate('+ (e.clientX+10) +'px,'+(e.clientY+10)+'px)';
    const dest = document.elementFromPoint(e.clientX,e.clientY)?.closest('#studio-hotbar button:not([hidden])');
    if (dest !== over) { over?.classList.remove('drop-target'); dest?.classList.add('drop-target'); over=dest; }
  });
  document.addEventListener('pointerup', e => {
    if (!pointer || e.pointerId !== pointer.id) return;
    if (pointer.ghost) {
      cancelClick=true; setTimeout(()=>{cancelClick=false},0);
      const dest=document.elementFromPoint(e.clientX,e.clientY)?.closest('#studio-hotbar button:not([hidden])');
      if (dest && !locked()) {
        const i=dest===add ? entries.indexOf(null) : Number(dest.dataset.slot);
        if(i>=0) assign(i,pointer.entry,pointer.from);
      }
    }
    finish();
  });
  document.addEventListener('click',e=>{if(cancelClick){e.preventDefault();e.stopImmediatePropagation()}},true);
  document.addEventListener('pointercancel',finish); window.addEventListener('blur',finish);
  bar.hidden=false;
  return {switchProject,persist,render,forgetSelection,pick,addFromPalette,cancelAdding};
}
