// Document, model and resource operations for the SwiftUI client. No editor controls live here.
import { invoke } from '@tauri-apps/api/core';
import { isAbsolute } from '@tauri-apps/api/path';
import { getCurrentWindow } from '@tauri-apps/api/window';
import { NativeViewport, post } from './native-geometry.js';
import { BlockCatalog, loadArchive } from './resource-pack.js';
import { NativePackLoader } from './native-pack-cache.js';
import { BuildScene, boundsOf, cellKey, emptyProject, MAX_COORDINATE } from './scene.js';
import { editorMcp } from './editor-mcp.js';
import { ModelPreview } from './model-preview.js';
import { floorTexture } from './floor-texture.js';
import { blockEntityKind, defaultJigsaw, DYE_COLORS } from './block-entities.js';
import { minecraftVersionFor, MINECRAFT_RELEASES, dataVersionFor } from './minecraft-versions.js';
import { chooseStructureFiles, configureMcp, connectMcp, decodeBase64, fileInfo, minecraftTranslations, packsOnDisk,
  readStructureFile, safeFilename, saveFile, saveReplayFile, saveStructureAs, saveStructureFile, structureFileInfo,
  STRUCTURE_FORMATS, mcpResourcePackSource } from './desktop.js';
import cobblestoneImage from './cobblestone-preview.js';

const modelPreview = new ModelPreview(), projectClipboard = {selection:null};
const favoritesKey = 'buildermcp.blockFavorites';
const hotbarKey = path => 'buildermcp.hotbar:' + path;
const startBlock = 'minecraft:cobblestone';
function readSaved(key) {
  try { return JSON.parse(localStorage.getItem(key)); } catch { return null; }
}
let favorites = new Set(readSaved(favoritesKey) ?? []);
let catalog = new BlockCatalog([], 'zh_cn'), packs = new Map(), mcp = {};
let mcpAccess = 'disabled', allowMcpPackImport = false, packBusy = false, packProgress = '', packQueue = Promise.resolve();
let activeProject = createProjectTab(emptyProject(), null, true), build = activeProject.scene;
const projectTabs = [activeProject], brushTools = new Set(['place','replace','fill']);
let pointerLocation = null;
let brush = null, brushEntity, tool = 'select', firstCorner = null, selectedSlot = -1;
let adding = false, cursor = null, query = '', category = 'all', modId = '', favoritesOnly = false, highlight = false;
let projectBusy = false, unobserveScene, viewport, scheduled, paletteRevision = 0, lastStatus = '';
let recording = null, lastRecording = null, playback = null, activeReplayExport = null;
const replayExports = new Map(), REPLAY_STEP_MS = 200;
const tools = {select:'点选方块',box:'点击框选区域的第一个角点',place:'点击放置方块',replace:'点击方块替换',erase:'点击擦除方块',fill:'点击填充区域的第一个角点',pick:'点击吸取方块',paste:'点击确认粘贴'};
const errorMessage = e => e?.message ?? String(e);
function handleError(e) { post({type:'error',message:errorMessage(e)}); }
function status(message) { lastStatus = message; refresh(); }
const stateChannel = new MessageChannel();
stateChannel.port1.onmessage = () => { scheduled = false; publishState(); };
function refresh() {
  if (!scheduled) {
    scheduled = true;
    stateChannel.port2.postMessage(0);
  }
}
function previewIdentifier(item) {
  return item.entity || Object.keys(item.state.properties ?? {}).length
    ? JSON.stringify([item.state,item.entity ?? null]) : item.state.name;
}
function publishState() {
  const bounds = build.bounds;
  const selected = build.selected, first = selected[0], singleType = first && selected.every(b=>b.state.name===first.state.name);
  const kind = selected.length === 1 && blockEntityKind(first.state.name);
  const entity = kind ? first.blockEntity ?? (kind==='jigsaw'?defaultJigsaw(first.state):{}) : {};
  const entries = activeProject.slots.map((item,i)=>item && {slot:i,name:item.state.name,previewID:previewIdentifier(item),label:catalog.blocks.get(item.state.name)?.label ?? (item.state.name===startBlock?'圆石':item.state.name),order:item.order??i}).filter(Boolean).sort((a,b)=>a.order-b.order);
  post({type:'state',...projectInfo(), title:activeProject.file?.path ? fileInfo(activeProject.file.path).filename : build.name,
    tabs:projectTabs.map(p=>({id:p.id,name:p.file?.path ? fileInfo(p.file.path).filename : p.scene.name,dirty:isProjectDirty(p),active:p===activeProject})),
    bounds:bounds?.size ?? [], boundsMin:bounds?.min ?? [], selection:boundsOf(selected), selected:selected.length, label:singleType?catalog.label(first.state.name):'', block:singleType?first.state.name:'',
    properties:catalog.selectionProperties(selected), entityKind:kind||'', entity, brush:brush?.name??'', brushLabel:brush?catalog.label(brush.name):'',
    brushOptions:brush?Object.entries(catalog.stateProperties(brush.name)).map(([key,options])=>({key,options,value:brush.properties?.[key]??options[0]})):[],
    undo:!!build.history.length,redo:!!build.future.length,canPaste:!!build.clipboardSize, tool,slots:entries, selectedSlot,adding,
    packs:[...packs.values()].reverse().map(p=>({id:p.id,name:p.name,path:p.path??'',kind:p.kind,loaded:!!p.data,error:p.error??''})),
    packBusy,packProgress, mcp,mcpAccess,allowMcpPackImport, status:lastStatus, recording:!!recording,
    replay:!!playback,canReplay:!!lastRecording, locked:replayViewLocked(), exporting:!!activeReplayExport,
    progress:recording?'录制中 · '+recording.steps.length:playback?'回放 · '+playback.index+' / '+lastRecording.steps.length:activeReplayExport?.info.status??'',
    layer:viewport?.layer??0,grid:viewport?.grid.visible??true,projection:viewport?.projection??'perspective', cursor:cursor??null,
    favoritesOnly,category,modId,highlight, paletteRevision});
}
function publishPalette() {
  const blocks=catalog.find(query,category,modId).filter(b=>!favoritesOnly||favorites.has(b.name));
  post({type:'palette',revision:paletteRevision,namespaces:catalog.namespaces,items:blocks.map(b=>({id:b.name,name:b.label,favorite:favorites.has(b.name)}))});
  const scoped = query.trim() || category!=='all' || modId || favoritesOnly;
  const ids = new Set(blocks.map(b=>b.name));
  viewport?.setSearchHighlight(highlight && scoped ? name=>ids.has(name) : null);
  refresh();
}
const previewCache = new Map();
async function preview(name, id, revision) {
  if (revision !== paletteRevision) return;
  if (!previewCache.has(id)) {
    const entry = id === name ? catalog.blocks.get(name)
      : activeProject.slots.find(item => item && previewIdentifier(item) === id);
    if (!entry) return;
    const canvas = document.createElement('canvas');
    canvas.width = canvas.height = 64;
    previewCache.set(id, modelPreview.draw(catalog,entry.state,canvas,id === name,entry.entity)
      .then(() => canvas.toDataURL('image/png').split(',')[1]));
  }
  const png = await previewCache.get(id);
  if (revision === paletteRevision) post({type:'preview',id,revision,png});
}
function createProjectTab(data,file=null,placeholder=false) {
  const scene = new BuildScene(data,projectClipboard);
  let slots = Array(9).fill(null);
  slots[0]={state:{name:startBlock}};
  const saved = file?.path && readSaved(hotbarKey(file.path));
  if (Array.isArray(saved)) slots=Array.from({length:9},(_,i)=> typeof saved[i]?.state?.name==='string'?saved[i]:null);
  return {id:crypto.randomUUID(),scene,file,placeholder,savedRevision:scene.revision,slots};
}
function persistSlots(project=activeProject) {
  if (project.file?.path) localStorage.setItem(hotbarKey(project.file.path),JSON.stringify(project.slots));
}
function chooseBrush(state,switchTool=true,entity) {
  brush=state ? catalog.state(state) : null; brushEntity=entity; selectedSlot=-1;
  if (brush && switchTool && !brushTools.has(tool)) toggleTool('place');
  if (!brush && brushTools.has(tool)) toggleTool('select');
  refresh();
}
function toggleTool(next) {
  if (brushTools.has(next) && !brush) return;
  tool=next; firstCorner=null;
  if (!brushTools.has(tool)) selectedSlot=-1;
  refreshHover(); viewport?.invalidate(); status(tools[tool]);
}
function assignSlot(index,entry,from) {
  const slots=activeProject.slots;
  if (index<0 || index>=9 || !entry) return;
  const order=slots[index]?.order ?? (slots[index]?index:1+Math.max(-1,...slots.map((v,i)=>v?v.order??i:-1)));
  if (Number.isInteger(from)) {
    if (from===index || !slots[index]) return;
    slots[from]={...slots[index],order:slots[from]?.order??from};
  }
  slots[index]={...entry,order}; adding=false; persistSlots(); pickSlot(index);
}
function pickSlot(index) {
  const entry=activeProject.slots[index];
  if (!entry) {status('此快捷键还没有对应的方块');return;}
  if (!catalog.blocks.has(entry.state.name)) {status('当前资源包缺少 '+entry.state.name);return;}
  chooseBrush(entry.state,true,entry.entity); selectedSlot=index; status(catalog.label(entry.state.name));
}
function activateProject(project) {
  if (!project || project===activeProject) return;
  cancelReplayExport('切换建筑已取消导出'); stopPlayback();
  activeProject.recording=recording; activeProject.lastRecording=lastRecording;
  activeProject=project; build=project.scene; recording=project.recording??null; lastRecording=project.lastRecording??null;
  selectedSlot=-1; adding=false; firstCorner=null; cursor=null;
  viewport.setBuild(build); viewport.frame(); observeScene(); refresh();
}
function observeScene() {
  unobserveScene?.();
  unobserveScene=build.onChange(change=>{recordSceneChange(change);refresh();});
}
function hover(hit) {
  const region=tool==='box'||tool==='fill';
  const previousCursor=cursor;
  cursor=tool==='place'||tool==='paste'?hit?.place:region?hit?.cell??hit?.place:hit?.cell;
  if (tool==='paste' && cursor && build.clipboardSize) viewport.setHover(cursor,cursor.map((n,i)=>n+build.clipboardSize[i]-1),'#a5e191');
  else viewport.setHover(firstCorner??cursor,cursor,tool==='erase'?'#ef938b':'#ffd28b');
  if (String(previousCursor ?? '') !== String(cursor ?? '')) post({type:'pointer', cursor:cursor ?? null});
}
function copySelection() { const result=build.copySelection();refresh();return result; }
function replayViewLocked() {return !!playback || activeReplayExport?.info.status==='rendering';}
const updateReplayProgress=refresh, updateReplayControls=refresh;
function enterReplayView(blocks) {viewport.startReplay(blocks);}
function leaveReplayView() {viewport.stopReplay();}

function isProjectDirty(project = activeProject) {
  return project.scene.revision !== project.savedRevision;
}

function requireSavedProject(discardUnsaved = false) {
  if (typeof discardUnsaved !== 'boolean') throw new Error('discard_unsaved must be a boolean.');
  if (!discardUnsaved && isProjectDirty()) {
    throw new Error('Save the current project or set discard_unsaved to true to replace it.');
  }
}


function clickScene(hit, event) {
  try {
    if (event.button === 1 || tool === 'pick') {
      const block = hit?.cell && build.blocks.get(cellKey(hit.cell));
      if (block) {
        chooseBrush(block.state, true, block.blockEntity);
        status(`已吸取 ${brush.name}`);
      }
      return;
    }
    if (tool === 'select') {
      const keys = event.shiftKey ? new Set(build.selection) : new Set();
      if (hit?.cell) {
        const key = cellKey(hit.cell);
        if (keys.has(key)) keys.delete(key);
        else keys.add(key);
      }
      build.select(keys);
      status(keys.size ? `已选中 ${keys.size.toLocaleString()} 个方块` : tools[tool]);
      return;
    }
    if (!hit) return;
    if (tool === 'paste') {
      const changes = build.pasteSelection(hit.place);
      toggleTool('select');
      status(changes ? `粘贴更新了 ${changes.toLocaleString()} 个方块` : '目标位置已有相同方块');
      return;
    }
    const blockEntity = brushEntity ?? null;
    if (tool === 'place') build.setBlocks([{ pos: hit.place, state: brush, blockEntity }]);
    if (tool === 'replace' && hit.cell) {
      const changes = build.selection.has(cellKey(hit.cell))
        ? build.paintSelection(brush, blockEntity)
        : build.setBlocks([{ pos: hit.cell, state: brush, blockEntity }]);
      status(changes ? `已替换 ${changes.toLocaleString()} 个方块` : '目标已是当前画笔状态');
    }
    if (tool === 'erase' && hit.cell) build.setBlocks([{ pos: hit.cell, state: null }]);
    if (tool === 'box' || tool === 'fill') {
      const pos = hit.cell ?? hit.place;
      if (!firstCorner) {
        firstCorner = pos;
        status(`起点 (${pos.join(', ')})，点击区域的另一角`);
        return;
      }
      if (tool === 'box') {
        const count = build.selectBox(firstCorner, pos);
        status(`已选中 ${count.toLocaleString()} 个方块`);
      } else {
        const count = build.fillBox(firstCorner, pos, brush, false, blockEntity);
        status(`填充更新了 ${count.toLocaleString()} 个方块`);
      }
      firstCorner = null;
      viewport.invalidate();
    }
  } catch (error) { handleError(error); }
}

function applyHistory(action) {
  if (!build[action]()) return false;
  firstCorner = null;
  viewport?.setHover(null);
  status(action === 'undo' ? '已撤销' : '已重做');
  return true;
}


function startRecording() {
  if (!viewport) throw new Error('三维视图不可用。');
  if (playback || activeReplayExport) throw new Error('请等回放或导出结束后再录制。');
  if (!recording) {
    // Scene edits replace block records. Keep the starting map and reuse its block data.
    recording = { blocks: new Map(build.blocks), steps: [] };
    status('已开始录制方块编辑');
    updateReplayControls();
  }
  return { recording: true, initialBlockCount: recording.blocks.size, stepCount: recording.steps.length };
}

function stopRecording() {
  if (!recording) return { recording: false, stopped: false, stepCount: 0, hasReplay: Boolean(lastRecording) };
  const stepCount = recording.steps.length;
  if (stepCount) lastRecording = recording;
  recording = null;
  status(stepCount ? `已录制 ${stepCount.toLocaleString()} 步操作` : '这次录制没有方块编辑');
  updateReplayControls();
  return { recording: false, stopped: true, stepCount, hasReplay: Boolean(lastRecording) };
}


function stopPlayback(message) {
  if (!playback) return;
  clearInterval(playback.timer);
  playback = null;
  try { leaveReplayView(); }
  finally { updateReplayControls(); }
  if (message) status(message);
}

function advancePlayback() {
  try {
    if (playback.index === lastRecording.steps.length) {
      stopPlayback('回放完成');
      return;
    }
    viewport.replayStep(lastRecording.steps[playback.index]);
    playback.index++;
    updateReplayProgress();
  } catch (error) {
    stopPlayback();
    handleError(error);
  }
}

function togglePlayback() {
  if (activeReplayExport) {
    cancelReplayExport('已取消回放导出');
    return;
  }
  if (playback) {
    stopPlayback('已停止回放');
    return;
  }
  playback = { index: 0, timer: null };
  try {
    enterReplayView(lastRecording.blocks);
    playback.timer = setInterval(advancePlayback, REPLAY_STEP_MS);
    updateReplayControls();
    status('正在回放操作，可按 Esc 停止');
  } catch (error) {
    stopPlayback();
    throw error;
  }
}

function cancelReplayExport(message) {
  const job = activeReplayExport;
  if (job?.info.status !== 'rendering') return;
  job.controller.abort();
  job.info.status = 'cancelled';
  activeReplayExport = null;
  try { leaveReplayView(); }
  finally { updateReplayControls(); }
  if (message) status(message);
}

async function runReplayExport(job, take, { canvas, draw }, path, overwrite) {
  const { info, controller: { signal } } = job;
  try {
    let video;
    try {
      enterReplayView(take.blocks);
      const { encodeReplayVideo } = await import('./replay-video.js');
      signal.throwIfAborted();
      video = await encodeReplayVideo(canvas, {
        frameCount: info.frameCount, frameDuration: REPLAY_STEP_MS / 1000, signal,
        drawFrame: index => {
          if (index) viewport.replayStep(take.steps[index - 1]);
          return draw(index * REPLAY_STEP_MS, signal);
        },
        onFrame: index => {
          if (signal.aborted) return;
          info.framesRendered = index + 1;
          updateReplayProgress();
        },
      });
    } finally {
      if (!signal.aborted) leaveReplayView();
    }
    signal.throwIfAborted();
    info.status = 'saving';
    updateReplayControls();
    const saved = await saveReplayFile(video, path, overwrite);
    Object.assign(info, saved, { status: 'completed' });
    status('已导出回放视频');
  } catch (error) {
    if (!signal.aborted) {
      Object.assign(info, { status: 'failed', error: errorMessage(error) });
      handleError(error);
    }
  } finally {
    if (activeReplayExport === job) {
      activeReplayExport = null;
      updateReplayControls();
    }
  }
}

async function exportReplay({ path, overwrite = false, max_edge = 1280 }) {
  if (path !== undefined && (typeof path !== 'string' || !/\.webm$/i.test(path) || !await isAbsolute(path))) {
    throw new Error('请提供 .webm 文件的绝对路径。');
  }
  if (!viewport) throw new Error('三维视图不可用。');
  if (recording || playback || activeReplayExport) throw new Error('请等录制、回放或导出结束后再导出。');
  if (!lastRecording) throw new Error('请先完成一段包含方块编辑的录制。');
  if (typeof overwrite !== 'boolean') throw new Error('overwrite must be a boolean.');
  if (!Number.isInteger(max_edge) || max_edge < 256 || max_edge > 1920) throw new Error('max_edge must be an integer between 256 and 1920.');

  const take = lastRecording;
  const capture = viewport.createReplayCapture(max_edge);
  const exportId = crypto.randomUUID();
  const frameCount = take.steps.length + 1;
  const info = {
    exportId, status: 'rendering', format: 'webm', stepCount: take.steps.length,
    framesRendered: 0, frameCount, durationMs: frameCount * REPLAY_STEP_MS,
    width: capture.canvas.width, height: capture.canvas.height,
  };
  const job = { info, controller: new AbortController() };
  activeReplayExport = job;
  replayExports.set(exportId, info);
  updateReplayControls();
  status('正在导出回放视频，可按 Esc 取消');
  void runReplayExport(job, take, capture, path ?? null, overwrite);
  return { ...info };
}

function getReplayExport({ export_id }) {
  const info = replayExports.get(export_id);
  if (!info) throw new Error('找不到该回放导出任务。');
  return { ...info };
}

function recordSceneChange({ reset, changes, side }) {
  if (reset) {
    cancelReplayExport();
    recording = lastRecording = null;
    if (playback) stopPlayback();
    else updateReplayControls();
  } else if (recording && changes?.size) {
    recording.steps.push({ changes, side });
    updateReplayProgress();
  }
}

async function projectAction(action) {
  if (projectBusy) throw new Error('另一个项目文件操作正在进行。');
  projectBusy = true;
  try { return await action(); }
  finally { projectBusy = false; }
}


function projectInfo(project = activeProject) {
  const { scene, file } = project;
  return {
    name: scene.name, minecraftVersion: minecraftVersionFor(scene.dataVersion),
    dataVersion: scene.dataVersion, blockCount: scene.blocks.size,
    path: file?.path ?? null, format: file?.format ?? null, dirty: isProjectDirty(project),
  };
}


function filePathKey(path) {
  return /^(?:[a-z]:[\\/]|\\\\)/i.test(path) ? path.replaceAll('\\', '/').toLowerCase() : path;
}

function findOpenProject(path, projects = projectTabs) {
  if (!path) return null;
  const key = filePathKey(path);
  return projects.find(project => project.file?.path && filePathKey(project.file.path) === key);
}


function replacePlaceholder() {
  const { placeholder, scene, file } = activeProject;
  return projectTabs.length === 1 && placeholder && !file && scene.lastRevision === 1;
}

function appendProject(project, replace = false) {
  if (replace || replacePlaceholder()) projectTabs.splice(projectTabs.indexOf(activeProject), 1, project);
  else projectTabs.push(project);
  activateProject(project);
}

function closeProjectTab(project) {
  return projectAction(async () => {
    if (!await confirmProjectClose('关闭项目', project)) return;
    const index = projectTabs.indexOf(project);
    projectTabs.splice(index, 1);
    if (project === activeProject) {
      if (!projectTabs.length) projectTabs.push(createProjectTab(emptyProject(build.dataVersion), null, true));
      activateProject(projectTabs[Math.min(index, projectTabs.length - 1)]);
    } else refresh();
  });
}

function newProject(name, dataVersion = build.dataVersion, replace = false) {
  const project = emptyProject(dataVersion);
  if (name !== undefined) project.name = name;
  appendProject(createProjectTab(project), replace);
  status('已新建项目');
  return projectInfo();
}

async function openProjectTabs(sources) {
  const opened = new Set();
  const added = [];
  const failed = [];
  for (const source of sources) {
    const path = typeof source === 'string' ? source : null;
    try {
      const existing = findOpenProject(path) ?? findOpenProject(path, added);
      if (existing) { opened.add(existing); continue; }
      const file = await readStructureFile(path);
      const project = createProjectTab(file.project, { path: file.path, format: file.format });
      added.push(project);
      opened.add(project);
    } catch (error) {
      failed.push({ file: path ?? source.name, error: errorMessage(error) });
    }
  }
  if (opened.size) {
    if (replacePlaceholder()) projectTabs.pop();
    for (const project of added) projectTabs.push(project);
    const first = opened.values().next().value;
    if (first === activeProject) refresh();
    else activateProject(first);
    status(`已打开 ${opened.size} 个项目${failed.length ? ` · ${failed.length} 个失败` : ''}`);
  }
  return { projects: [...opened].map(projectInfo), failed, active: projectInfo() };
}

function openEditorProjects(choose) {
  return projectAction(async () => {
    const result = await openProjectTabs(await choose());
    if (result.failed.length) handleError(result.failed.map(({ file, error }) => `${fileInfo(file).filename} · ${error}`).join('\n'));
    return result.projects.length;
  });
}

function openMcpProject({ path, paths, discard_unsaved }) {
  return projectAction(async () => {
    if (paths !== undefined) {
      if (path !== undefined || !Array.isArray(paths) || !paths.length || paths.length > 32 ||
        paths.some(file => typeof file !== 'string' || !file.trim())) throw new Error('Provide 1–32 file paths in paths, or one path.');
      return openProjectTabs(paths);
    }
    structureFileInfo(path);
    if (discard_unsaved !== undefined && typeof discard_unsaved !== 'boolean') throw new Error('discard_unsaved must be a boolean.');
    const existing = findOpenProject(path);
    if (existing && (existing !== activeProject || !discard_unsaved)) {
      activateProject(existing);
      return projectInfo();
    }
    requireSavedProject(discard_unsaved);
    const file = await readStructureFile(path);
    requireSavedProject(discard_unsaved);
    appendProject(createProjectTab(file.project, { path: file.path, format: file.format }), true);
    status('已打开 .' + file.format + ' · ' + build.blocks.size.toLocaleString() + ' 个方块');
    return projectInfo();
  });
}

function requireUnusedSavePath(path, project) {
  const owner = findOpenProject(path);
  if (owner && owner !== project) throw new Error('目标文件已经在另一个项目标签中打开。');
}


function saveMcpProject({ path, format, overwrite }) {
  return projectAction(() => {
    const { file } = activeProject;
    const explicitFile = path === undefined ? null : structureFileInfo(path);
    if (format !== undefined && !STRUCTURE_FORMATS.includes(format)) throw new Error(`Choose a format from ${STRUCTURE_FORMATS.join(', ')}.`);
    if (overwrite !== undefined && typeof overwrite !== 'boolean') throw new Error('overwrite must be a boolean.');
    const selectedFormat = format ?? explicitFile?.format ?? file?.format ?? 'litematic';
    if (explicitFile && explicitFile.format !== selectedFormat) {
      throw new Error('The file extension must match the selected structure format.');
    }
    const currentPath = file?.format === selectedFormat ? file.path : null;
    const target = path ?? currentPath;
    const replace = overwrite ?? (path === undefined && Boolean(target));
    requireUnusedSavePath(target, activeProject);
    return writeProject(activeProject, project => saveStructureFile(project, target, selectedFormat, replace));
  });
}


// Native controls and the pack parser use separate processes. The existing
// IPC and archive callbacks yield between packs without background timer waits.
const packLoader = new NativePackLoader({
  read: id => packsOnDisk.read(id),
  parse: (bytes, progress) => loadArchive(bytes, progress, () => Promise.resolve(), true),
});
function packProgressFor(pack, total, completed, { stage, processed, total: files }) {
  const label = {read:'读取文件', cache:'载入缓存', unpack:'解压资源', index:'索引文件'}[stage];
  showPackProgress({ total, completed, name: pack.name, stage: label, processed, files });
}
async function loadPack(pack, total, completed) {
  await packLoader.load(pack, progress => packProgressFor(pack, total, completed, progress));
}

async function importPack(path, total, completed, name) {
  showPackProgress({ total, completed, name, stage: '添加资源包' });
  const pack = await packsOnDisk.import(path);
  packs.set(pack.id, pack);
  await loadPack(pack, total, completed);
  if (pack.error) throw new Error(pack.error);
  return pack;
}

async function importPacks(paths, useSourceOrder = false) {
  if (!paths.length) return [];
  const failures = [];
  const total = paths.length;
  const imported = [];
  const previousOrder = [...packs.keys()];
  const byPath = new Map([...packs.values()].map(pack => [filePathKey(pack.path), pack]));
  let catalogChanged = false;
  for (const [completed, path] of paths.entries()) {
    const { filename } = fileInfo(path);
    try {
      const existing = byPath.get(filePathKey(path));
      if (existing) {
        if (!existing.data || existing.error) {
          await loadPack(existing,total,completed);
          catalogChanged = true;
          if (existing.error) throw new Error(existing.error);
        }
        imported.push(existing);
      } else {
        const pack = await importPack(path, total, completed, filename);
        byPath.set(filePathKey(path), pack);
        imported.push(pack);
        catalogChanged = true;
      }
    } catch (error) {
      failures.push(`${filename} · ${errorMessage(error)}`);
    }
  }
  if (useSourceOrder) {
    const group = new Set(imported.map(pack => pack.id));
    packs = new Map([...Array.from(packs).filter(([id])=>!group.has(id)), ...imported.map(pack=>[pack.id,pack])]);
  }
  const nextOrder = [...packs.keys()];
  const orderChanged = nextOrder.length !== previousOrder.length || nextOrder.some((id, i) => id !== previousOrder[i]);
  if (orderChanged) {
    showPackProgress({ total, completed: total, stage: '更新方块库' });
    try {
      await packsOnDisk.setOrder(nextOrder);
    } catch (error) {
      failures.push('保存资源包顺序失败。' + errorMessage(error));
    }
  }
  if (catalogChanged || orderChanged) updateCatalog();
  status(`已加载 ${imported.length} / ${total} 个资源包`);
  if (failures.length) throw new Error(failures.join('\n'));
  return imported;
}

function requireMcpPackImport() {
  if (mcpAccess !== 'read_write' || !allowMcpPackImport) {
    throw new Error('Resource pack import is disabled. Enable it in the editor’s MCP settings.');
  }
}

function importMcpResourcePack({ path }) {
  requireMcpPackImport();
  if (typeof path !== 'string' || !path.trim() || path.includes('\0')) {
    throw new Error('Provide an absolute resource pack path.');
  }
  return packAction(async () => {
    requireMcpPackImport();
    showPackProgress({ total: 1, name: fileInfo(path).filename, stage: '读取文件' });
    const source = await mcpResourcePackSource(path);
    requireMcpPackImport();
    const [{ id, name, kind, data }] = await importPacks([source]);
    return { id, name, kind, blockStateCount: data.states.size };
  }, { propagateError: true });
}

async function loadPacks() {
  const start = performance.now();
  try {
    await packAction(async () => {
      showPackProgress({ stage: '查找资源包' });
      for (const pack of await packsOnDisk.list()) packs.set(pack.id, pack);
      refresh();
      let lastReported = start, lastProgress = start;
      await packLoader.initialize([...packs.values()], (pack, completed, progress) => {
        if (performance.now() - lastReported > 1500) {
          lastReported = performance.now();
          post({type:'packProgressMetrics', ...packLoader.metrics, elapsedMs:Math.round(lastReported - start)});
        }
        if (performance.now() - lastProgress > 160) {
          lastProgress = performance.now();
          packProgressFor(pack, packs.size, completed, progress);
        }
      });
      if (packs.size) showPackProgress({ total: packs.size, completed: packs.size, stage: '更新方块库' });
      const catalogStart = performance.now();
      updateCatalog();
      packLoader.metrics.catalogMs = Math.round(performance.now() - catalogStart);
      const failed = [...packs.values()].filter(pack => pack.error).length;
      if (failed) status(`${failed} 个资源包未能加载`);
    });
  } finally {
    post({ type:'packStartup', ...packLoader.metrics, blocks:catalog.blocks.size,
      elapsedMs:Math.round(performance.now() - start) });
  }
}

async function writeProject(project, write) {
  const revision=project.scene.revision, snapshot=project.scene.snapshot();
  const saved=await write(snapshot);
  if (!saved) return null;
  project.file={path:saved.path,format:saved.format}; project.savedRevision=revision;
  persistSlots(project);status('已保存 '+fileInfo(saved.path).filename);
  return {...saved,blockCount:snapshot.blocks.length};
}
async function saveCurrentProject(format,project=activeProject) {
  if (!format && !project.file?.format) {
    const answer = await ask({kind:'format',name:project.scene.name});
    if (answer.choice!=='save') return null;
    format=answer.format;
  }
  const existing=!format && project.file?.path;
  const type=format??project.file.format;
  return writeProject(project, snapshot => existing ? saveStructureFile(snapshot,existing,type,true) :
    saveStructureAs(snapshot,safeFilename(snapshot.name),type,path=>requireUnusedSavePath(path,project)));
}
async function exportStructureCopy(format, version) {
  const project = activeProject;
  const snapshot = project.scene.snapshot();
  if (!snapshot.blocks.length) throw new Error('请先放置方块，再导出建筑。');
  if (!STRUCTURE_FORMATS.includes(format)) throw new Error('未知结构格式。');
  if (format !== 'mcstructure' && version !== undefined && version !== snapshot.dataVersion) {
    if (!MINECRAFT_RELEASES.some(([, id]) => id === version)) throw new Error('未知 Java 版导出版本。');
    snapshot.dataVersion = version;
  }
  const name = safeFilename(snapshot.name) + (project.file?.format === format ? '-副本' : '');
  const saved = await saveStructureAs(snapshot, name, format, path => {
    if (findOpenProject(path)) throw new Error('导出副本需要选择其他文件名。');
  }, { preserveOrigin: false });
  if (saved) status('已导出 ' + fileInfo(saved.path).filename);
}
let resolvePrompt;
function ask(info) {
  if (resolvePrompt) throw new Error('请先完成当前操作。');
  post({type:'prompt',...info});
  return new Promise(resolve=>{resolvePrompt=resolve;});
}
async function confirmProjectClose(operation,project) {
  if (!isProjectDirty(project)) return true;
  const answer=await ask({kind:'unsaved',name:project.scene.name,operation,format:project.file?.format??''});
  if (answer.choice!=='save') return answer.choice==='discard';
  return !!await saveCurrentProject(project.file?.format?undefined:answer.format,project) && !isProjectDirty(project);
}
function packAction(action) {
  const work=packQueue.then(async()=>{
    packBusy=true;refresh();
    try {return await action();} finally {packBusy=false;packProgress='';refresh();}
  });
  packQueue=work.catch(()=>{}); return work;
}
function showPackProgress(progress) {
  packProgress=progress?[progress.name,progress.stage,progress.files?progress.processed+' / '+progress.files:''].filter(Boolean).join(' · '):'';
  refresh();
}
let catalogGeneration=0;
const translations=new Map();
function updateCatalog() {
  const loaded=[...packs.values()].filter(p=>p.data).map(p=>p.data);
  const version=loaded.findLast(p=>p.minecraftVersion)?.minecraftVersion;
  const generation=++catalogGeneration;
  function rebuild(labels) {
    catalog=new BlockCatalog(loaded,'zh_cn',labels?new Map([['zh_cn',labels]]):new Map());
    if (modId && !catalog.namespaces.includes(modId)) modId='';
    modelPreview.setCatalog();previewCache.clear();paletteRevision++;
    viewport.setCatalog(catalog);
    if (brush && !catalog.blocks.has(brush.name)) chooseBrush(null);
    publishPalette(); refresh();
  }
  rebuild(translations.get(version));
  if (version && !translations.has(version)) minecraftTranslations(version,'zh_cn').then(result=>{
    if (result.unavailable) return;
    const labels=new Map(Object.entries(result.labels));translations.set(version,labels);
    if (generation===catalogGeneration) rebuild(labels);
  }).catch(e=>console.warn(errorMessage(e)));
}
function frame(preset='angled',projection) {viewport.frame(preset,projection);refresh();}
function applySettings(update) {
  return configureMcp(update).then(result=>{
    mcp=result;mcpAccess=mcp.access;allowMcpPackImport=mcp.allowPackImport;refresh();
  });
}
function setFilter(args) {
  query=args.query??query;category=args.category??category;modId=args.modId??modId;
  favoritesOnly=args.favorites??favoritesOnly;highlight=args.highlight??highlight;publishPalette();
}
function blockAtSlotOrPalette(name) {
  const b=catalog.blocks.get(name);
  return name===brush?.name ? {state:brush,entity:brushEntity} : b?{state:b.state}:null;
}
function refreshHover() {
  if (viewport) hover(pointerLocation ? pointInViewport(pointerLocation) : null);
}
function pointInViewport(args) {
  const rect=viewport.canvas.getBoundingClientRect();
  return viewport.pick(rect.x+args.x*rect.width,rect.y+args.y*rect.height);
}
const actions={
  filter:setFilter,preview:a=>preview(a.name,a.id,a.revision), tool:a=>toggleTool(a.name),
  choose:a=>{
    const entry=blockAtSlotOrPalette(a.name);if (!entry) return;
    if (adding) return assignSlot(activeProject.slots.indexOf(null),entry);
    if (brush?.name===a.name && brushTools.has(tool) && Object.keys(catalog.stateProperties(a.name)).length) post({type:'brushProperties'});
    chooseBrush(entry.state,true,entry.entity);
  },
  brushProperty:a=>chooseBrush({name:brush.name,properties:{...brush.properties,[a.key]:a.value}},true,brushEntity),
  favorite:a=>{if (!favorites.delete(a.name)) favorites.add(a.name);localStorage.setItem(favoritesKey,JSON.stringify([...favorites]));publishPalette();},
  add:()=>{adding=!adding;status(adding?'从方块库选一种材料':'');},
  cancelAdd:()=>{if (adding) {adding=false;status('');}},
  slot:a=>pickSlot(a.index),
  removeSlot:a=>{activeProject.slots[a.index]=null;if (a.index===selectedSlot) selectedSlot=-1;persistSlots();status('已从快捷栏移出');},
  dropSlot:a=>{
    const from=a.from, index=a.index<0?activeProject.slots.indexOf(null):a.index;
    const entry=Number.isInteger(from)?activeProject.slots[from]:blockAtSlotOrPalette(a.name);
    assignSlot(index,entry,from);
  },
  hover:a=>{if (viewport.freeStart) return; pointerLocation = a.clear ? null : a; refreshHover(); viewport.invalidate();},
  click:a=>{
    if (viewport.freeStart) return;
    viewport.cancelTransition();
    pointerLocation = a;
    const hit = pointInViewport(a);
    hover(hit);
    clickScene(hit,{button:a.middle?1:0,shiftKey:a.shift});
    refreshHover();viewport.invalidate();
  },
  camera:a=>viewport.moveCamera(a),resize:a=>{const host=viewport.host;host.style.width=Math.max(1,a.width)+'px';host.style.height=Math.max(1,a.height)+'px';viewport.resize();},
  view:a=>{viewport.navigate(a);refresh();},
  frame:a=>{viewport.navigate({...a,name:'fit'});refresh();},
  grid:a=>{viewport.grid.visible=a.visible;},
  projection:a=>{viewport.setProjection(a.name,a.floorY);refresh();},
  freeBegin:a=>{
    pointerLocation = null;
    hover(null);
    viewport.enterFreeView(a.floorY);
    refresh();
  },
  freeStep:a=>{if (viewport.freeStart) viewport.flyCamera(a);},
  freeEnd:a=>{viewport.exitFreeView(a.floorY);refresh();},
  layer:a=>{if (!Number.isInteger(a.value)||Math.abs(a.value)>MAX_COORDINATE) throw new Error('工作层超出范围');viewport.setLayer(a.value);refresh();},
  all:()=>{toggleTool('select');build.select(build.blocks.keys());},delete:()=>build.removeSelection(),
  copy:copySelection,paste:()=>{if (build.clipboardSize) toggleTool('paste');},
  undo:()=>applyHistory('undo'),redo:()=>applyHistory('redo'),
  transform:a=>build.transform(a),rotate:a=>build.transform({rotation:a.value}),
  selectionProperty:a=>{if (a.value) build.setBlocks(build.selected.map(({pos,state})=>({pos,state:{...state,properties:{...state.properties,[a.key]:a.value}}})));},
  entity:a=>{const block=build.selected[0];if(build.selection.size===1)build.setBlocks([{pos:block.pos,state:block.state,blockEntity:a.value}]);},
  new:()=>projectAction(()=>newProject()),open:()=>openEditorProjects(chooseStructureFiles),
  tab:a=>{if(!projectBusy) activateProject(projectTabs.find(p=>p.id===a.id));},
  close:a=>{const p=projectTabs.find(p=>p.id===a.id)??activeProject;return closeProjectTab(p);},
  exportCopy:a=>projectAction(()=>exportStructureCopy(a.format, a.version)),
  save:a=>projectAction(()=>saveCurrentProject(a.format)),metadata:a=>build.setMetadata(a.name,a.version),
  png:async()=>{const image=await viewport.capture(1920,{transparent:true});if (await saveFile(decodeBase64(image.data),safeFilename(build.name)+'-透明渲染','png'))status('已导出透明图片');},
  import:a=>packAction(async()=>{
    let paths = a.paths;
    if (a.kind === 'archive-folder' && paths.length) {
      paths = await invoke('list_resource_pack_archives',{path:paths[0]});
      if (!paths.length) throw new Error('所选文件夹中没有 ZIP 或 JAR 文件。');
    }
    return importPacks(paths,a.kind==='instance');
  }),
  reload:a=>packAction(async()=>{const p=packs.get(a.id);if(p){await loadPack(p,1,0);updateCatalog();}}),
  removePack:a=>packAction(async()=>{await packsOnDisk.remove(a.id);packs.delete(a.id);await packLoader.remove(a.id);updateCatalog();}),
  order:a=>packAction(async()=>{
    if(new Set(a.ids).size!==packs.size || a.ids.some(id=>!packs.has(id))) return;
    const ids=a.ids.slice().reverse();await packsOnDisk.setOrder(ids);packs=new Map(ids.map(id=>[id,packs.get(id)]));updateCatalog();
  }),
  mcp:a=>applySettings(a),record:()=>recording?stopRecording():startRecording(),
  replay:()=>{if(playback||activeReplayExport||lastRecording)togglePlayback();},
  escape:a=>{
    if (adding) {adding=false;status('');return;}
    if (playback || activeReplayExport) {togglePlayback();return;}
    if (tool==='paste') {toggleTool('select');return;}
    if (!a.editing) {firstCorner=null;build.select([]);viewport.setHover(null);viewport.invalidate();status(tools[tool]);}
  },
  prompt:a=>{const resolve=resolvePrompt;resolvePrompt=null;resolve?.(a);},
  files:async a=>{const files=a.paths.filter(p=>STRUCTURE_FORMATS.includes(fileInfo(p).extension));
    const archives=a.paths.filter(p=>['zip','jar'].includes(fileInfo(p).extension));if(archives.length)await packAction(()=>importPacks(archives));
    if(files.length)await openEditorProjects(()=>files);}
};
window.builderFloorBlocks = (query = '') => catalog.find(query).map(({ name, label }) => ({ id: name, name: label }));
window.builderFloorTexture = (id, cells) => floorTexture(catalog, id, cells);
window.builderLightingParameters = async (encoded, settings, overrides) => {
  const {bslParameters, readBSLArchive} = await import('./lighting-profile.js');
  return encoded ? readBSLArchive(decodeBase64(encoded), overrides) : bslParameters(settings, overrides);
};
window.builderAction=async(name,args={})=>{
  try {
    if (!Object.hasOwn(actions,name)) throw new Error('未知编辑操作 '+name);
    if (replayViewLocked() && !['preview','resize','grid','cancelAdd','replay','escape','prompt','files','tab','close','open','new'].includes(name)) return;
    await actions[name](args);
  } catch(error){handleError(error);}
};
viewport=new NativeViewport(document.getElementById('render-target'),build,catalog,{refreshHover});
observeScene();
post({type:'setup',versions:MINECRAFT_RELEASES,colors:Object.keys(DYE_COLORS),cobblestone:cobblestoneImage.split(',')[1]});
publishPalette(); refresh();
await getCurrentWindow().onCloseRequested(async e=>{
  e.preventDefault();if(projectBusy)return;
  try {await projectAction(async()=>{
    const revisions=[];
    for(const project of projectTabs){if(!await confirmProjectClose('关闭窗口',project))return;revisions.push(project.scene.revision);}
    if(projectTabs.some((p,i)=>p.scene.revision!==revisions[i]))throw new Error('保存期间建筑已更改。');
    await getCurrentWindow().destroy();
  });}catch(error){handleError(error);}
});
await loadPacks();
const editor={
  projectInfo,openProjects:()=>projectTabs.map(p=>({...projectInfo(p),active:p===activeProject})),
  access:()=>mcpAccess,importResourcePack:importMcpResourcePack,applyHistory,copySelection,startRecording,stopRecording,exportReplay,getReplayExport,
  newProject:({name,minecraft_version,data_version,discard_unsaved})=>projectAction(()=>{
    requireSavedProject(discard_unsaved);const version=minecraft_version===undefined?data_version:dataVersionFor(minecraft_version);
    if(minecraft_version!==undefined&&version===undefined) throw new Error('请选择受支持的 Minecraft Java 版本。');
    return newProject(name,version,true);
  }),openProject:openMcpProject,saveProject:saveMcpProject,cameraInfo:()=>viewport.cameraInfo(),
  setCamera:(p,t,projection)=>viewport.setCamera(p,t,projection),setProjection:p=>viewport.setProjection(p),frame,
  capture:(w,o)=>viewport.capture(w,o),renderBlockStates:(states,follow)=>modelPreview.renderBlockStates(catalog,states,viewport.blockPreviewCamera(follow)),
  packs:()=>[...packs.values()].map(p=>({id:p.id,name:p.name,kind:p.kind,loaded:!!p.data})),catalog:()=>catalog,status
};
mcp=await connectMcp(editorMcp(()=>build,editor));mcpAccess=mcp.access;allowMcpPackImport=mcp.allowPackImport;refresh();
