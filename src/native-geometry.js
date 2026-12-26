import { NativeNavigation } from './native-navigation.js';
import { encodeBase64 } from './desktop.js';

const luminousTextures = new Set(['lantern','sea_lantern','glowstone','shroomlight','redstone_lamp_on',
  'ochre_froglight_top','ochre_froglight_side','verdant_froglight_top','verdant_froglight_side',
  'pearlescent_froglight_top','pearlescent_froglight_side','lava_still','lava_flow'].map(name=>'minecraft:block/'+name));

export const post = message => window.webkit.messageHandlers.builderNative.postMessage(message);

export function bytes(array) {
  return encodeBase64(new Uint8Array(array.buffer, array.byteOffset, array.byteLength));
}
export function nativeEmission(texture, emission) {
  return luminousTextures.has(texture) ? 15 : Math.round((emission || 0) * 15);
}
export function imageData(image) {
  if (image.toDataURL) return image.toDataURL('image/png').split(',')[1];
  const canvas = document.createElement('canvas');
  canvas.width = image.width;
  canvas.height = image.height;
  canvas.getContext('2d').drawImage(image, 0, 0);
  return canvas.toDataURL('image/png').split(',')[1];
}

// Model resolution stays shared with the structure exporter. Only changed mesh batches
// and texture frames cross to the native scene. Camera movement sends no block data.
export class NativeViewport extends NativeNavigation {
  requestFrame() {
    if (this.frameQueued) return;
    if (this.viewDirty) {
      if (!this.frameChannel) {
        this.frameChannel = new MessageChannel();
        this.frameChannel.port1.onmessage = () => {
          this.frameQueued = false;
          this.drawPendingFrame();
        };
      }
      clearTimeout(this.textureTimer);
      this.textureTimer = null;
      this.frameQueued = true;
      this.frameChannel.port2.postMessage(0);
    } else if (!this.textureTimer && this.animatedTextures.size) {
      this.textureTimer = setTimeout(() => {
        this.textureTimer = null;
        this.drawPendingFrame();
      }, 50);
    }
  }
  drawPendingFrame() {
    this.advanceTextures(performance.now());
    if (this.viewDirty) {
      this.viewDirty = false;
      this.render();
    }
    if (this.animatedTextures.size) this.requestFrame();
  }
  clearViews() {
    this.geometryDirty = true;
    super.clearViews();
  }
  rebuildChunk(key) {
    this.geometryDirty = true;
    super.rebuildChunk(key);
  }
  render({ drawWebGL = false } = {}) {
    super.render({ drawWebGL });
    this.camera.updateMatrixWorld();
    const {matrixWorld,projectionMatrix} = this.camera;
    if (this.geometryDirty || this.hoverLayer !== this.layer || !this.hoverCamera?.equals(matrixWorld) ||
        !this.hoverProjection?.equals(projectionMatrix)) {
      this.callbacks.refreshHover?.();
      this.hoverCamera ??= matrixWorld.clone();
      this.hoverProjection ??= projectionMatrix.clone();
      this.hoverCamera.copy(matrixWorld); this.hoverProjection.copy(projectionMatrix); this.hoverLayer = this.layer;
    }
    if (this.geometryDirty || !this.sentViews) {
      this.geometryDirty = false;
      this.sendGeometry();
    }
    this.sendTextures();
    this.sendGuides();
  }
  sendGeometry() {
    if (!this.sentViews) {
      this.sentViews = new Map();
      this.sentShapes = new WeakSet();
      this.sentTextures = new Map();
    }
    for (const key of this.sentViews.keys()) {
      if (!this.views.has(key)) {
        post({type:'chunk', key, meshes:[]});
        this.sentViews.delete(key);
      }
    }
    for (const [key, view] of this.views) {
      if (this.sentViews.get(key) === view) continue;
      const meshes = view.children.map(mesh => {
        const g = mesh.geometry, material = mesh.material, id = g.uuid;
        if (!this.sentShapes.has(g)) {
          if (!g.attributes.normal) g.computeVertexNormals();
          post({type:'shape', id, position:bytes(g.attributes.position.array),
            normal:bytes(g.attributes.normal.array), faceLight:bytes(g.userData.faceLight),
            uv:bytes(g.attributes.uv.array), color:bytes(g.attributes.color.array),
            indices:bytes(Uint32Array.from(g.index.array))});
          this.sentShapes.add(g);
        }
        const emission = nativeEmission(mesh.userData.textureSource.key, mesh.userData.emission);
        return {shape:id, emission, translucent:mesh.userData.translucent || material.transparent, transient:mesh.userData.ownsGeometry, texture:mesh.userData.textureSource.texture.uuid, double:material.side === 2,
          marker:this.markers.has(mesh), cells:bytes(Int32Array.from(mesh.userData.cells.flat()))};
      });
      post({type:'chunk', key, meshes});
      this.sentViews.set(key, view);
    }
  }
  sendGuides() {
    const box = node => node.visible ? {center:node.position.toArray(), size:node.scale.toArray(), color:node.material.color.getHexString()} : null;
    const camera = {...this.cameraInfo(), quaternion:this.camera.quaternion.toArray(), projectionMatrix:this.camera.projectionMatrix.toArray(), layer:this.layer,
      selection:box(this.selectionOutline), hover:box(this.hoverOutline)};
    const encoded = JSON.stringify(camera);
    if (encoded !== this.sentCamera) {
      post({type:'camera',...camera});
      this.sentCamera = encoded;
    }
    const geo = this.searchOutline?.geometry, attr = geo?.getAttribute('cell');
    const matchKey = [this.searchOutline?.visible,geo?.uuid,attr?.version,geo?.instanceCount].join('/');
    if (matchKey !== this.sentMatches) {
      post({type:'matches', cells:this.searchOutline?.visible ? bytes(attr.array.subarray(0,geo.instanceCount*3)) : ''});
      this.sentMatches = matchKey;
    }
  }
  advanceTextures(time) {
    const changed = super.advanceTextures(time);
    if (changed) this.sendTextures();
    return changed;
  }
  sendTextures() {
    if (!this.sentTextures) return;
    for (const {texture,users,translucent} of this.textures.values()) {
      if (!users || !texture.image || texture.version === this.sentTextures.get(texture.uuid)) continue;
      post({type:'texture', id:texture.uuid, translucent:Boolean(translucent), png:imageData(texture.image)});
      this.sentTextures.set(texture.uuid, texture.version);
    }
  }
  setCatalog(catalog) {
    post({type:'resetGeometry'});
    this.sentViews?.clear(); this.sentTextures?.clear(); this.sentShapes = new WeakSet();
    super.setCatalog(catalog);
  }
}
