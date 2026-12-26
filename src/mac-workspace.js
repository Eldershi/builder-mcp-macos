import { invoke } from '@tauri-apps/api/core';

const root = document.documentElement;
const bridge = () => window.webkit?.messageHandlers?.builderStudio;
const byId = id => document.getElementById(id);
const panels = [
  {id: 'library', title: '方块库', hiddenClass: 'hide-library'},
  {id: 'inspector', title: '检查器', hiddenClass: 'hide-inspector'},
];
const symbolOf = button => button?.querySelector('svg[data-mac-symbol]')?.dataset.macSymbol;

function installMacSymbolImages(symbols) {
  const rules = [];
  for (const [name, png] of Object.entries(symbols)) {
    const icon = 'svg[data-mac-symbol="' + CSS.escape(name) + '"]';
    const mask = 'url("data:image/png;base64,' + png + '")';
    rules.push('.mac-studio ' + icon + '{background-color:currentColor;mask:' + mask + ' center/contain no-repeat}');
    rules.push('.mac-studio ' + icon + '>*{visibility:hidden}');
  }
  if (symbols['bookmark.fill']) {
    rules.push('.mac-studio [aria-pressed="true"]>svg[data-mac-symbol="bookmark"]{mask-image:url("data:image/png;base64,' + symbols['bookmark.fill'] + '")}');
  }
  const style = document.createElement('style');
  style.textContent = rules.join('\n');
  document.head.append(style);
}

export function presentMacExport() {
  if (!root.classList.contains('mac-studio') || !bridge()) return false;
  bridge().postMessage({type: 'export'});
  return true;
}

function arrangePalette() {
  const scroll = byId('palette-scroll');
  const well = document.createElement('div');
  well.className = 'studio-palette-well';
  scroll.before(well);
  well.append(scroll);
  function updateEdges() {
    well.classList.toggle('has-items-above', scroll.scrollTop > 1);
    well.classList.toggle('has-items-below', scroll.scrollHeight - scroll.clientHeight - scroll.scrollTop > 1);
  }
  scroll.addEventListener('scroll', updateEdges, {passive:true});
  const observer = new ResizeObserver(updateEdges);
  observer.observe(scroll);
  observer.observe(byId('palette'));
  updateEdges();

  const library = document.querySelector('.library');
  const footer = document.createElement('div');
  footer.className = 'studio-library-tools';
  const filter = document.createElement('div');
  filter.className = 'studio-filters studio-popover';
  filter.id = 'studio-filters';
  filter.popover = 'auto';
  filter.setAttribute('role','group');
  filter.setAttribute('aria-label','筛选条件');
  filter.innerHTML = `<div class="section-heading"><strong>筛选</strong><button type="button" data-clear>清除条件</button></div>
    <label class="palette-select"><span>类别</span><select id="studio-category"></select></label>`;
  const categories = byId('palette-filters');
  const categorySelect = filter.querySelector('select');
  for (const item of categories.children) categorySelect.add(new Option(item.dataset.category === 'all' ? '全部类别' : item.textContent, item.dataset.category));
  categorySelect.addEventListener('change', () => categories.querySelector('[data-category="'+categorySelect.value+'"]').click());
  categories.hidden = true;
  byId('block-language').closest('label').hidden = true;
  const mod = byId('block-mod-id'), high = byId('palette-highlight'), search = byId('palette-search');
  const control = document.createElement('button');
  control.className = 'studio-filter-button';
  control.type = 'button';
  control.setAttribute('aria-label','筛选方块');
  control.setAttribute('aria-controls',filter.id);
  control.popoverTargetElement = filter;
  control.append(mod.closest('label').querySelector('svg'));
  const summary = document.createElement('div');
  summary.className = 'studio-filter-summary';
  filter.append(mod.closest('label'),high.closest('label'));
  footer.append(search.closest('label'),control);
  library.append(summary,footer,filter);
  function sync() {
    const selected = categories.querySelector('[aria-pressed="true"]');
    if (selected) categorySelect.value=selected.dataset.category;
    const scope = [categorySelect.value !== 'all' && selected?.textContent,mod.value].filter(Boolean).join(' · ');
    summary.textContent = scope; summary.hidden = !scope;
    control.classList.toggle('active',Boolean(scope || high.checked));
    control.title = ['筛选方块', scope, high.checked && '画布高亮已开启'].filter(Boolean).join(' · ');
  }
  filter.querySelector('[data-clear]').addEventListener('click', () => {
    search.value=''; mod.value='';
    if (byId('palette-favorites').getAttribute('aria-pressed')==='true') byId('palette-favorites').click();
    categories.querySelector('[data-category="all"]').click();
    sync();
  });
  filter.addEventListener('change',sync);
  new MutationObserver(sync).observe(mod,{childList:true});
  function position() {
    if (!filter.matches(':popover-open')) return;
    const r=footer.getBoundingClientRect();
    filter.style.width=(r.width-12)+'px';
    filter.style.left=(r.left+6)+'px';
    filter.style.top=Math.max(6,r.top-filter.offsetHeight-4)+'px';
  }
  filter.addEventListener('toggle',position);
  new ResizeObserver(position).observe(footer);
  sync();
}

export function installStepper(input) {
  const row = document.createElement('div');
  row.className = 'studio-stepfield';
  const axisLabel = input.closest('.axis-inputs label');
  if (axisLabel) axisLabel.replaceWith(row);
  else if (input.parentElement.tagName === 'LABEL') {
    const old = input.parentElement;
    const wrapper = document.createElement('div');
    wrapper.className = old.className || 'studio-number-setting';
    const label = document.createElement('label');
    label.textContent = old.textContent.trim();
    input.id ||= 'studio-number-' + input.name;
    label.htmlFor = input.id;
    input.setAttribute('aria-label',label.textContent);
    old.replaceWith(wrapper);
    wrapper.append(label,row);
  } else input.before(row);
  const pair = document.createElement('div');
  pair.className = 'studio-stepper';
  row.append(input,pair);
  for (const [direction,verb] of [[1,'增加'],[-1,'减少']]) {
    const button = document.createElement('button');
    button.type='button';
    button.className = direction > 0 ? 'up' : 'down';
    button.title = verb + input.getAttribute('aria-label');
    button.setAttribute('aria-label',button.title);
    const step = () => {
      if (input.disabled || input.readOnly || input.closest('[inert]')) return;
      const before = input.value;
      if (direction > 0) input.stepUp(); else input.stepDown();
      if (before !== input.value) {
        input.dispatchEvent(new Event('input',{bubbles:true}));
        input.dispatchEvent(new Event('change',{bubbles:true}));
      }
    };
    let timer, repeated;
    const stop = () => clearTimeout(timer);
    button.addEventListener('pointerdown',e=>{
      if(e.button!==0)return;
      repeated=false;
      button.setPointerCapture(e.pointerId);
      const repeat=()=>{repeated=true;step();timer=setTimeout(repeat,85)};
      timer=setTimeout(repeat,420);
    });
    for (const type of ['pointerup','pointercancel','lostpointercapture']) button.addEventListener(type,stop);
    button.addEventListener('click',e=>{if(!repeated || e.detail===0)step();repeated=false});
    pair.append(button);
  }
}

function arrangePanels(viewport) {
  arrangePalette();
  const scene = document.querySelector('.scene-section');
  const groups = document.createElement('template');
  groups.innerHTML = `
    <section class="inspector-section studio-document">
      <div class="section-heading"><h3>文档</h3></div>
      <dl class="scene-stats"><div><dt>平台</dt><dd data-slot="edition"></dd></div></dl>
    </section>
    <section class="inspector-section studio-plane">
      <h3>工作平面</h3>
      <dl class="scene-stats">
        <div><dt><label for="work-layer">工作层 Y</label></dt><dd data-slot="work-layer"></dd></div>
        <div><dt>指针坐标</dt><dd data-slot="cursor-position"></dd></div>
      </dl>
    </section>`;
  const groupsRoot = groups.content;
  for (const slot of groupsRoot.querySelectorAll('[data-slot]')) slot.append(byId(slot.dataset.slot));
  const versionRow = byId('minecraft-version').closest('div');
  versionRow.querySelector('dt').textContent = '导出版本';
  groupsRoot.querySelector('.studio-document dl').append(versionRow);
  groupsRoot.querySelector('.section-heading').append(byId('scene-settings'));
  scene.after(groupsRoot);
  for (const input of [...document.querySelectorAll('.axis-inputs input'),byId('work-layer'),byId('mcp-port')]) installStepper(input);

  const axisHeadings = document.createElement('div');
  axisHeadings.className = 'studio-axis-headings';
  axisHeadings.setAttribute('aria-hidden', 'true');
  axisHeadings.innerHTML = '<span>X</span><span>Y</span><span>Z</span>';
  byId('transform').prepend(axisHeadings);
  const rotation = byId('transform').querySelector('.transform-row');
  rotation.setAttribute('role', 'group');
  rotation.setAttribute('aria-label', '旋转 90°');
  const rotationLabel = document.createElement('span');
  rotationLabel.textContent = '旋转 90°';
  rotationLabel.setAttribute('aria-hidden', 'true');
  rotation.prepend(rotationLabel);
  const deleteButton = byId('delete-selection');
  deleteButton.setAttribute('aria-label', '删除选区');
  deleteButton.replaceChildren(deleteButton.querySelector('svg'));
  rotation.append(deleteButton);

  const brush = document.createElement('p');
  brush.className = 'studio-brush';
  document.querySelector('.inspector-title').after(brush);
  const status = byId('status-message');
  status.classList.add('studio-status');
  const progress = byId('replay-progress');
  progress.classList.add('studio-progress');
  viewport.append(status, progress);
  let timer;
  new MutationObserver(() => {
    status.classList.add('visible');
    clearTimeout(timer);
    timer = setTimeout(() => status.classList.remove('visible'), 4400);
  }).observe(status, {childList:true, characterData:true, subtree:true});
  return brush;
}

export async function attachMacWorkspace(getBrushLabel, defaultSymbols) {
  const viewport = byId('viewport');
  const tools = ['select','box','place','replace','erase','fill','pick'].map(id => document.querySelector('#tools [data-tool="' + id + '"]'));
  let brushName;
  const commands = new Map();
  const menus = [...document.querySelectorAll('#topbar .dropdown')].map(dropdown => {
    const menu = dropdown.querySelector('.menu');
    const items = [...menu.children].map((item, index) => {
      if (item.tagName === 'HR') return null;
      const command = byId(item.dataset.command) || item;
      const id = command.id || (menu.id + '-' + index);
      commands.set(id, command);
      return { id, item, command };
    });
    if (menu.id === 'view-menu') {
      const cameraItems = items.filter(entry => entry && (entry.id.startsWith('view-') || entry.id.startsWith('projection-')));
      return {name: '视角', items: cameraItems};
    }
    return {name: dropdown.querySelector('[aria-haspopup]').textContent.trim(), items};
  });
  tools.forEach(button => commands.set(button.dataset.tool, button));
  const dock = document.createElement('div');
  dock.className = 'mac-tool-anchor';
  viewport.append(dock);
  for (const panel of panels) root.classList.remove(panel.hiddenClass);

  let previous = '';
  let scheduled = false;
  function update() {
    scheduled = false;
    if (!bridge() || !root.classList.contains('mac-studio')) return;
    const rect = dock.getBoundingClientRect();
    const modal = !!document.querySelector('dialog[open]');
    const blocked = modal || !!document.querySelector(':popover-open') || !byId('export-menu').hidden;
    const disabled = el => modal || el.disabled || !!el.closest('[inert]');
    const activeTool = tools.find(el => el.getAttribute('aria-pressed') === 'true')?.dataset.tool;
    const brushMode = ['place', 'replace', 'fill'].includes(activeTool);
    root.dataset.studioTool = activeTool || 'paste';
    const brushText = brushMode ? getBrushLabel() : '';
    if (brushName.textContent !== brushText) brushName.textContent = brushText;
    const recording = byId('record-edits'), replay = byId('replay-edits');
    const hotbar=byId('studio-hotbar'), barRect=hotbar.getBoundingClientRect();
    const barItems=[...hotbar.querySelectorAll('button:not([hidden])')].map(button=>{
      const slot=button.getBoundingClientRect();
      return {x:slot.left-barRect.left, y:slot.top-barRect.top, w:slot.width, h:slot.height,
        add:button.id === 'hotbar-add',
        image:button.dataset.preview ?? '', active:button.getAttribute('aria-pressed')==='true',
        over:button.classList.contains('drop-target')};
    });
    const payload = {
      hotbar:{rect:[barRect.x,barRect.y,barRect.width,barRect.height],items:barItems,
        show:!modal && !hotbar.inert && !byId('file-drop-hint').matches(':popover-open')},
      type: 'state', title: byId('project-name')?.textContent || '方块工坊',
      dirty: byId('project-dirty')?.hidden === false, modal,
      rect: [rect.x, rect.y, rect.width, rect.height], showDock: !blocked,
      toolbar: {
        'frame': {enabled: !disabled(byId('frame'))},
        'grid-toggle': {enabled: !disabled(byId('grid-toggle')), selected: byId('grid-toggle').getAttribute('aria-pressed') === 'true'},
        'recording': {enabled: !disabled(recording) || !disabled(replay), selected: recording.classList.contains('recording') || replay.classList.contains('playing')},
      },
      tools: tools.map(el => ({id: el.dataset.tool, symbol: symbolOf(el), title: el.getAttribute('aria-label'), hint: el.title, enabled: !disabled(el), selected: el.getAttribute('aria-pressed') === 'true'})),
      menus: [{
        name: '面板显示',
        items: panels.map(({id, title, hiddenClass}) => ({
          id, title, enabled: !modal, checked: !root.classList.contains(hiddenClass),
        })),
      }, ...menus.map(({name, items}) => {
        const rows = [];
        for (const entry of items) {
          if (!entry) { rows.push({separator:true}); continue; }
          const {id, item, command} = entry;
          if (item.hidden) continue;
          const symbol = symbolOf(item.hasAttribute('data-command-label') ? command : item) || '';
          const title = (item.hasAttribute('data-command-label') && command.getAttribute('aria-label')) || item.querySelector('span')?.textContent || item.textContent;
          rows.push({id, symbol, title, enabled: !disabled(command), checked: command.getAttribute('aria-pressed') === 'true'});
        }
        return {name, items: rows};
      })],
    };
    const serialized = JSON.stringify(payload);
    if (previous !== serialized) { previous = serialized; bridge().postMessage(payload); }
  }
  function schedule() {
    if (!scheduled) { scheduled = true; requestAnimationFrame(update); }
  }
  window.addEventListener('studio-command', ({detail}) => {
    if (document.querySelector('dialog[open]')) return;
    const panel = panels.find(({id}) => id === detail);
    if (panel) {
      root.classList.toggle(panel.hiddenClass);
    } else {
      const command = commands.get(detail);
      if (command && !command.disabled && !command.closest('[inert]')) command.click();
    }
    schedule();
  });
  function ready() {
    window.addEventListener('studio-symbol-images', event => installMacSymbolImages(event.detail), {once:true});
    const symbols = new Set([...defaultSymbols, 'bookmark.fill', 'minus.circle']);
    for (const el of document.querySelectorAll('svg[data-mac-symbol]')) symbols.add(el.dataset.macSymbol);
    bridge().postMessage({type:'symbols', names:[...symbols]});
    brushName = arrangePanels(viewport);
    root.classList.add('mac-studio');
    if (CSS.supports('-apple-visual-effect', '-apple-system-glass-material')) {
      for (const panel of document.querySelectorAll('.library,.inspector')) {
        panel.style.setProperty('-apple-visual-effect', '-apple-system-glass-material');
      }
      root.classList.add('studio-system-glass');
    }
    for (const el of document.querySelectorAll('[title*="Ctrl"], kbd')) {
      if (el.title) el.title = el.title.replaceAll('Ctrl+', '⌘').replaceAll('Shift+', '⇧');
      if (el.tagName === 'KBD') el.textContent = el.textContent.replaceAll('Ctrl+', '⌘').replaceAll('Shift+', '⇧').replace(/^Ctrl$/, '⌘');
    }
    const geometry = new ResizeObserver(schedule);
    geometry.observe(viewport); geometry.observe(byId('studio-hotbar'));
    new MutationObserver(schedule).observe(byId('studio-hotbar'),{subtree:true,attributes:true,attributeFilter:['class','hidden','style']});
    window.addEventListener('studio-hotbar-changed',schedule);
    window.addEventListener('studio-hotbar-native',()=>root.classList.add('native-hotbar'),{once:true});
    new MutationObserver(schedule).observe(root, {attributes: true, attributeFilter: ['class']});
    new MutationObserver(schedule).observe(document.body, {
      attributes:true, attributeFilter:['disabled','aria-pressed','open','inert','hidden','aria-current','aria-label'],
      subtree:true, childList:true, characterData:true,
    });
    window.addEventListener('resize', schedule);
    document.addEventListener('toggle', schedule, true);
    root.classList.remove('studio-starting');
    update();
  }
  window.addEventListener('studio-ready', ready, {once:true});
  await invoke('attach_mac_workspace');
}
