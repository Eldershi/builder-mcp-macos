import * as THREE from 'three';
import { Viewport } from './viewport.js';

const { clamp, degToRad, lerp } = THREE.MathUtils;
const clearance = 0.16;
const floorLimit = y => Number.isFinite(y) ? y + clearance : -Infinity;
const valid = vector => vector.toArray().every(n => Number.isFinite(n) && Math.abs(n) <= 5_000_000);

export class NativeNavigation extends Viewport {
  commitPose(eye, target, floorY) {
    const lift = Math.max(0, floorLimit(floorY) - eye.y);
    eye.y += lift;
    target.y += lift;
    if (!valid(eye) || !valid(target)) return;
    this.camera.position.copy(eye);
    this.controls.target.copy(target);
    this.controls.update();
    this.invalidate();
  }

  moveCamera({ mode, dx, dy, height, amount, x = .5, y = .5, floorY }) {
    if (this.replaying || this.freeStart) return;
    this.cancelTransition();
    const { camera, controls } = this;
    const target = controls.target.clone();
    const offset = camera.position.clone().sub(target);
    const span = camera.isOrthographicCamera
      ? (camera.top - camera.bottom) / camera.zoom
      : 2 * offset.length() * Math.tan(degToRad(camera.getEffectiveFOV() / 2));
    if (mode === 'zoom') {
      if (![amount, x, y].every(Number.isFinite)) return;
      const factor = Math.exp(clamp(amount, -2, 2));
      let scale;
      if (camera.isOrthographicCamera) {
        const zoom = clamp(camera.zoom / factor, controls.minZoom, controls.maxZoom);
        scale = camera.zoom / zoom;
        camera.zoom = zoom;
        camera.updateProjectionMatrix();
      } else {
        const distance = offset.length();
        scale = clamp(distance * factor, controls.minDistance, controls.maxDistance) / distance;
        offset.multiplyScalar(scale);
      }
      // Dolly on the pointer ray. With parallel rays only the target plane moves.
      const anchor = new THREE.Vector3((clamp(x,0,1)-.5) * this.perspectiveCamera.aspect, .5-clamp(y,0,1), 0);
      target.addScaledVector(anchor.applyQuaternion(camera.quaternion), span * (1-scale));
    } else {
      if (![dx, dy, height].every(Number.isFinite) || height <= 0) return;
      if (mode === 'orbit') {
        const a = new THREE.Spherical().setFromVector3(offset);
        const rate = Math.PI / Math.max(600, height);
        a.theta -= dx * rate;
        const limit = Math.acos(clamp((floorLimit(floorY)-target.y) / a.radius, -1, 1));
        a.phi = clamp(a.phi - dy * rate * .62, 0, limit);
        offset.setFromSpherical(a.makeSafe());
      } else if (mode === 'pan') {
        const shift = new THREE.Vector3(-dx, dy, 0).applyQuaternion(camera.quaternion);
        target.addScaledVector(shift, span / height);
      } else return;
    }
    this.commitPose(target.clone().add(offset), target, floorY);
  }

  enterFreeView(floorY) {
    if (this.replaying || this.freeStart) return;
    this.cancelTransition();
    this.freeStart = this.pose();
    this.freeMoved = false;
    this.setProjection('perspective');
    const eye = this.camera.position.clone();
    const distance = clamp(this.controls.getDistance(), 1, 4);
    const target = eye.clone().addScaledVector(this.camera.getWorldDirection(new THREE.Vector3()), distance);
    this.commitPose(eye, target, floorY);
  }

  flyCamera({ forward = 0, strafe = 0, rise = 0, dx = 0, dy = 0, dt = 0, floorY }) {
    if (this.replaying || ![forward,strafe,rise,dx,dy,dt].every(Number.isFinite) || dt < 0) return;
    if (Math.max(Math.abs(forward),Math.abs(strafe),Math.abs(rise)) > 1) return;
    if (!dx && !dy && !forward && !strafe && !rise) return;
    this.cancelTransition();
    const eye = this.camera.position.clone();
    const a = new THREE.Spherical().setFromVector3(eye.clone().sub(this.controls.target));
    // Relative mouse motion turns the eye in place. WASD stays in the XZ plane.
    a.theta -= dx * degToRad(.16);
    a.phi = clamp(a.phi - dy * degToRad(.16), degToRad(.1), degToRad(179.9));
    const s = Math.sin(a.theta), c = Math.cos(a.theta);
    const direction = new THREE.Vector3(strafe*c - forward*s, rise, -strafe*s - forward*c);
    eye.addScaledVector(direction.clampLength(0,1), 6 * Math.min(dt, .1));
    this.commitPose(eye, eye.clone().sub(new THREE.Vector3().setFromSpherical(a)), floorY);
    this.freeMoved = true;
  }

  exitFreeView(floorY) {
    const original = this.freeStart;
    this.freeStart = null;
    if (this.replaying || !original) return;
    if (!this.freeMoved) {
      this.setProjection(original.projection);
      this.applyPose(original, floorY);
      return;
    }
    // Re-anchor the next orbit on the visible face without moving the eye.
    const eye = this.camera.position.clone();
    const forward = this.camera.getWorldDirection(new THREE.Vector3());
    let distance;
    if (this.group && this.raycaster) {
      this.camera.updateMatrixWorld();
      this.group.updateMatrixWorld();
      this.raycaster.setFromCamera(new THREE.Vector2(), this.camera);
      distance = this.raycaster.intersectObject(this.group,true).find(hit => hit.object.material.visible)?.distance;
    }
    if (!distance && this.build.bounds) {
      const { min, size } = this.build.bounds;
      const center = new THREE.Vector3(...min.map((n,i) => n+size[i]/2));
      const depth = center.sub(eye).dot(forward);
      if (depth > 0) distance = depth;
    }
    const length = clamp(distance ?? 4, this.controls.minDistance, this.controls.maxDistance);
    this.commitPose(eye, eye.clone().addScaledVector(forward,length), floorY);
  }

  rotateToPreset(preset) {
    if (preset !== 'sky' && preset !== 'level') return super.rotateToPreset(preset);
    if (this.replaying) return;
    const { camera, controls } = this;
    const direction = camera.position.clone().sub(controls.target).setY(0);
    if (!direction.lengthSq()) direction.set(0, 0, 1);
    if (preset === 'level') {
      direction.setLength(controls.getDistance());
      camera.position.copy(controls.target).add(direction);
      controls.update();
      this.invalidate();
      return;
    }

    // Look up from above the floor, keeping the structure in the foreground.
    const { min, size } = this.build.bounds ?? { min: [-3, -1, -3], size: [7, 4, 7] };
    const radius = Math.hypot(size[0], size[2]) / 2;
    const eyeHeight = Math.min(1.62, size[1] * .35);
    const distance = radius + Math.max(4, 4 * radius / this.perspectiveCamera.aspect, 2.6 * size[1], 9 * eyeHeight);
    const center = new THREE.Vector3(min[0] + size[0] / 2, min[1] + eyeHeight, min[2] + size[2] / 2);
    const eye = center.clone().add(direction.setLength(distance));
    const target = center.setY(center.y + distance * Math.tan(THREE.MathUtils.degToRad(8)));
    this.setCamera(eye.toArray(), target.toArray(), 'perspective');
  }

  pose() {
    const target = this.controls.target.clone();
    return { target, angle:new THREE.Spherical().setFromVector3(this.camera.position.clone().sub(target)),
             zoom:this.camera.zoom, projection:this.projection };
  }

  applyPose({target, angle, zoom}, floorY) {
    if (this.camera.zoom !== zoom) {
      this.camera.zoom = zoom;
      this.camera.updateProjectionMatrix();
    }
    const limit = Math.acos(clamp((floorLimit(floorY) - target.y) / angle.radius, -1, 1));
    const orbit = angle.clone();
    orbit.phi = Math.min(orbit.phi, limit);
    const eye = new THREE.Vector3().setFromSpherical(orbit.makeSafe()).add(target);
    this.commitPose(eye,target.clone(),floorY);
  }

  cancelTransition() {
    if (this.transitionTimer != null) clearTimeout(this.transitionTimer);
    this.transitionTimer = null;
  }

  // Only user-initiated presets glide. File loading, replay and MCP commands
  // must expose the final pose immediately to subsequent operations.
  navigate({name, floorY, animate = false}) {
    if (this.replaying || this.freeStart) return;
    this.cancelTransition();
    if (name === 'sky') this.setProjection('perspective');
    const from = this.pose();
    if (name === 'fit') this.frame(undefined, this.projection);
    else this.rotateToPreset(name);
    const to = this.pose();
    if (!animate) { this.applyPose(to,floorY); return; }

    const delta = to.angle.theta - from.angle.theta;
    const yaw = Math.atan2(Math.sin(delta),Math.cos(delta));
    const start = performance.now();
    const duration = 200 + 100 * Math.abs(yaw) / Math.PI;
    const step = () => {
      this.transitionTimer = null;
      if (this.replaying || this.freeStart) return;
      const p = clamp((performance.now() - start) / duration, 0, 1);
      if (p >= 1) { this.applyPose(to,floorY); return; }
      const t = p * p * (3-2*p);
      this.applyPose({
        angle: new THREE.Spherical(from.angle.radius * Math.pow(to.angle.radius / from.angle.radius,t),
          lerp(from.angle.phi,to.angle.phi,t), from.angle.theta + yaw*t),
        target: from.target.clone().lerp(to.target,t),
        zoom: from.zoom * Math.pow(to.zoom/from.zoom,t)
      },floorY);
      this.transitionTimer = setTimeout(step,16);
    };
    step();
  }

  setProjection(name, floorY) {
    this.cancelTransition();
    super.setProjection(name);
    if (Number.isFinite(floorY)) this.applyPose(this.pose(),floorY);
  }

  startReplay(blocks) {
    this.cancelTransition();
    this.freeStart = null;
    super.startReplay(blocks);
  }

  setBuild(build) {
    this.cancelTransition();
    this.freeStart = null;
    super.setBuild(build);
  }
}
