import assert from 'node:assert/strict';
import { test } from 'node:test';
import * as THREE from 'three';
import { OrbitControls } from 'three/addons/controls/OrbitControls.js';
import { NativeViewport } from '../src/native-geometry.js';

function editor(projection, floorY = 0, aspect = 1.6) {
  const v = Object.create(NativeViewport.prototype);
  v.invalidate = () => {};
  v.build = { bounds: { min: [0, floorY, 0], max: [8, floorY + 5, 4], size: [9, 6, 5] } };
  v.camera = v.perspectiveCamera = new THREE.PerspectiveCamera(35, aspect);
  v.orthographicCamera = new THREE.OrthographicCamera(-aspect, aspect, 1, -1);
  v.controls = new OrbitControls(v.camera);
  const tangent = Math.tan(THREE.MathUtils.degToRad(v.camera.fov / 2));
  Object.assign(v.controls, { minDistance: .75, maxDistance: 4_000_000,
    minZoom: 1 / (4_000_000 * tangent), maxZoom: 1 / (.75 * tangent) });
  v.frame('angled', projection);
  return v;
}

function sameView(a, b) {
  assert.equal(a.projection, b.projection);
  for (const name of ['position', 'target', 'fov', 'height']) {
    if (!(name in a)) continue;
    const expected = [b[name]].flat();
    [a[name]].flat().forEach((n, i) => assert.ok(Math.abs(n - expected[i]) < 1e-7,
      name + ': ' + n + ' != ' + expected[i]));
  }
}

function zoomAtPointer(v, x, y, amount) {
  // Use ray casting independently of the editor's zoom implementation.
  v.camera.updateMatrixWorld();
  const ndc = new THREE.Vector2(x * 2 - 1, 1 - y * 2);
  const plane = new THREE.Plane().setFromNormalAndCoplanarPoint(
    v.camera.getWorldDirection(new THREE.Vector3()), v.controls.target);
  const ray = new THREE.Raycaster();
  ray.setFromCamera(ndc, v.camera);
  const point = ray.ray.intersectPlane(plane, new THREE.Vector3());
  assert.ok(point);
  v.moveCamera({ mode: 'zoom', x, y, amount });
  v.camera.updateMatrixWorld();
  const screen = point.project(v.camera);
  assert.ok(Math.hypot(screen.x - ndc.x, screen.y - ndc.y) < 1e-7, 'zoom moved the pointer anchor');
}

for (const projection of ['perspective', 'orthographic']) {
  test(projection + ' zoom holds the point under the pointer, including the zoom limit', () => {
    for (const aspect of [.8, 1.8]) {
      const v = editor(projection, -31, aspect);
      for (const [x, y] of [[.74, .19], [.12, .84]]) {
        const start = v.cameraInfo(), initial = v.viewDistance;
        zoomAtPointer(v, x, y, -.43);
        assert.ok(v.viewDistance < initial);
        zoomAtPointer(v, x, y, .43);
        sameView(v.cameraInfo(), start);
      }
      for (let i = 0; i < 6; i++) zoomAtPointer(v, .83, .34, -1);
      const limit = v.cameraInfo();
      zoomAtPointer(v, .27, .69, -1);
      sameView(v.cameraInfo(), limit);
    }
  });

  test(projection + ' orbit, pan and zoom are reversible and independent of event frequency', () => {
    for (const gesture of [
      { mode:'orbit', dx:73, dy:-37, height:900 },
      { mode:'pan', dx:-126, dy:68, height:900 },
      { mode:'zoom', x:.28, y:.71, amount:-.6 },
    ]) {
      const one = editor(projection), many = editor(projection);
      const start = one.cameraInfo();
      function scaled(factor) {
        const change = { ...gesture };
        for (const key of ['dx', 'dy', 'amount']) if (key in change) change[key] *= factor;
        return change;
      }
      one.moveCamera(gesture);
      assert.notDeepEqual(one.cameraInfo(), start);
      for (let i = 0; i < 24; i++) many.moveCamera(scaled(1 / 24));
      sameView(one.cameraInfo(), many.cameraInfo());
      one.moveCamera(scaled(-1));
      sameView(one.cameraInfo(), start);
    }
  });

  test(projection + ' the floor guards orbit, pan and zoom without blocking views from below when hidden', () => {
    for (const floorY of [-64, 0, 12]) {
      const orbit = { mode:'orbit', dx:0, dy:-26, height:900 };
      const v = editor(projection, floorY);
      v.rotateToPreset('level');
      for (let i = 0; i < 12; i++) {
        v.moveCamera({ ...orbit, floorY });
        assert.ok(v.camera.position.y > floorY, 'orbit crossed the floor');
      }
      v.moveCamera({ ...orbit, dy:26, floorY });
      assert.ok(v.camera.position.y > floorY);
      for (let i = 0; i < 12; i++) v.moveCamera(orbit);
      assert.ok(v.camera.position.y < floorY, 'hidden floor blocked orbit');

      const low = editor(projection, floorY);
      low.setCamera([4.5, floorY + 1, 21], [4.5, floorY + 3, 2.5], projection);
      low.moveCamera({ mode:'zoom', x:.5, y:.5, amount:1, floorY });
      assert.ok(low.camera.position.y > floorY, 'zoom crossed the floor');
      low.moveCamera({ mode:'pan', dx:0, dy:-550, height:900, floorY });
      assert.ok(low.camera.position.y > floorY, 'pan crossed the floor');
    }
  });

  test(projection + ' pointer zoom and floor constraints never move a replay camera', () => {
    const v = editor(projection), initial = v.cameraInfo();
    v.replaying = true;
    v.moveCamera({ mode:'zoom', amount:.5, x:.8, y:.2, floorY:90 });
    v.moveCamera({ mode:'orbit', dx:90, dy:-110, height:840, floorY:90 });
    v.moveCamera({ mode:'pan', dx:27, dy:83, height:840, floorY:90 });
    assert.deepEqual(v.cameraInfo(), initial);
  });
}

test('dragging upward from the sky preset keeps the camera above the gate floor', () => {
  const v = editor('perspective');
  v.setCamera([17, 4.2, 18], [4.5, 2.3, 2.5]);
  v.rotateToPreset('sky');
  const start = v.camera.position.clone();
  v.moveCamera({ mode:'orbit', dx:-60, dy:-42.5, height:900, floorY:0 });
  assert.ok(v.camera.position.y > 0);
  assert.ok(v.camera.position.distanceTo(start) > .01);
  const forward = v.camera.getWorldDirection(new THREE.Vector3());
  assert.ok(forward.y > 0, 'looking up unexpectedly flipped into a downward view');
});

function fly(v, input, fps = 60, frames = 1) {
  const event = { forward:0, strafe:0, rise:0, dx:0, dy:0, dt:1 / fps, ...input };
  for (let i = 0; i < frames; i++) v.flyCamera(event);
}

function heading(v) {
  return v.camera.getWorldDirection(new THREE.Vector3()).setY(0).normalize();
}

test('flight movement uses the horizontal heading and a world-space vertical axis', () => {
  for (const pitch of [-7, 6]) {
    const v = editor('perspective');
    v.setCamera([8, 10 + pitch, 12], [3, 10, 4]);
    v.enterFreeView();
    const start = v.cameraInfo();
    const ahead = heading(v), up = new THREE.Vector3(0, 1, 0);
    const right = ahead.clone().cross(up);
    for (const [key, axis] of [['forward', ahead], ['strafe', right], ['rise', up]]) {
      fly(v, { [key]:1 }, 60, 60);
      const displacement = v.camera.position.clone().sub(new THREE.Vector3(...start.position));
      assert.ok(displacement.distanceTo(axis.clone().multiplyScalar(6)) < 1e-7, key);
      fly(v, { [key]:-1 }, 60, 60);
      sameView(v.cameraInfo(), start);
    }
  }
});

test('three-axis flight maintains six blocks per second at 30, 60 and 120 Hz', () => {
  let reference;
  for (const fps of [30, 60, 120]) {
    const v = editor('perspective');
    v.enterFreeView();
    const start = v.camera.position.clone();
    fly(v, { forward:1, strafe:1, rise:1 }, fps, fps);
    const delta = v.camera.position.clone().sub(start);
    assert.ok(Math.abs(delta.length() - 6) < 1e-7, 'diagonal speed at ' + fps + ' Hz');
    assert.ok(Math.abs(delta.y - 6 / Math.sqrt(3)) < 1e-7);
    if (reference) sameView(v.cameraInfo(), reference);
    reference = v.cameraInfo();
  }
});

test('mouse look turns right and down in place, independently of event frequency', () => {
  const v = editor('perspective'), fine = editor('perspective');
  v.enterFreeView();
  fine.enterFreeView();
  const start = v.cameraInfo(), eye = v.camera.position.clone();
  const right = heading(v).cross(new THREE.Vector3(0, 1, 0));
  const before = v.camera.getWorldDirection(new THREE.Vector3());
  fly(v, { dx:30, dy:12 });
  assert.ok(v.camera.position.distanceTo(eye) < 1e-7);
  const after = v.camera.getWorldDirection(new THREE.Vector3());
  assert.ok(after.dot(right) > 0 && after.y < before.y);
  fly(fine, { dx:5, dy:2 }, 120, 6);
  sameView(fine.cameraInfo(), v.cameraInfo());
  fly(v, { dx:-30, dy:-12 });
  sameView(v.cameraInfo(), start);
});

test('descent stops at the floor, releases immediately and allows travel below a hidden floor', () => {
  for (const floorY of [-20, 0, 14]) {
    const v = editor('perspective', floorY);
    v.setCamera([5, floorY + 2, 12], [5, floorY + 2, 1]);
    v.enterFreeView(floorY);
    fly(v, { rise:-1, floorY }, 60, 60);
    const y = v.camera.position.y;
    assert.ok(y > floorY && y < floorY + 2);
    fly(v, { rise:1, floorY });
    assert.ok(v.camera.position.y > y);
    fly(v, { rise:-1 }, 60, 60);
    assert.ok(v.camera.position.y < floorY);
  }
});

test('invalid flight samples and flight during replay cannot move the camera', () => {
  const v = editor('perspective');
  v.enterFreeView();
  const start = v.cameraInfo();
  for (const input of [
    { forward:NaN }, { strafe:Infinity }, { rise:-Infinity }, { dx:NaN }, { dy:Infinity },
    { forward:2 }, { strafe:-2 }, { rise:4 }, { forward:1, dt:NaN }, { forward:1, dt:-1 }, { strafe:1, dt:Infinity },
  ]) {
    fly(v, input);
    sameView(v.cameraInfo(), start);
  }
  v.replaying = true;
  fly(v, { forward:1, strafe:-1, rise:1, dx:-30, dy:18, floorY:90 });
  sameView(v.cameraInfo(), start);
});

test('idle free look returns to the original framing, heading and projection', () => {
  for (const projection of ['perspective', 'orthographic']) {
    const v = editor(projection);
    v.moveCamera({ mode:'zoom', x:.78, y:.6, amount:-.3 });
    const start = v.cameraInfo(), facing = v.camera.getWorldDirection(new THREE.Vector3());
    v.enterFreeView(0);
    assert.equal(v.projection, 'perspective');
    assert.ok(v.camera.getWorldDirection(new THREE.Vector3()).distanceTo(facing) < 1e-7);
    const free = v.cameraInfo();
    v.moveCamera({ mode:'orbit', dx:50, dy:50, height:900 });
    v.navigate({ name:'top', animate:false });
    sameView(v.cameraInfo(), free);
    v.exitFreeView(0);
    sameView(v.cameraInfo(), start);
  }
});

test('leaving flight re-anchors orbit on the first visible face without a jump', () => {
  const v = editor('orthographic');
  v.group = new THREE.Group();
  v.raycaster = new THREE.Raycaster();
  const block = new THREE.Mesh(new THREE.BoxGeometry(2, 2, 2), new THREE.MeshBasicMaterial());
  block.position.y = 2;
  v.group.add(block);
  v.setCamera([0, 2, 10], [0, 2, 0]);
  v.enterFreeView(0);
  fly(v, { forward:1 }, 60, 60);
  const eye = v.camera.position.clone(), facing = v.camera.getWorldDirection(new THREE.Vector3());
  v.exitFreeView(0);
  assert.equal(v.projection, 'perspective');
  assert.ok(v.camera.position.distanceTo(eye) < 1e-7);
  assert.ok(v.camera.getWorldDirection(new THREE.Vector3()).distanceTo(facing) < 1e-7);
  const surface = new THREE.Vector3(0, 2, 1);
  assert.ok(v.controls.target.distanceTo(surface) < 1e-7);
  v.moveCamera({ mode:'orbit', dx:50, dy:0, height:900, floorY:0 });
  assert.ok(v.controls.target.distanceTo(surface) < 1e-7);
  assert.ok(v.camera.position.distanceTo(eye) > .01);
  block.geometry.dispose();
  block.material.dispose();
});

test('projection changes keep the camera above a visible floor after zooming out', () => {
  const v = editor('orthographic');
  v.setCamera([4.5, 1, 21], [4.5, 3, 2.5]);
  v.moveCamera({ mode:'zoom', amount:1, floorY:0 });
  const distance = v.viewDistance;
  v.setProjection('perspective', 0);
  assert.ok(v.camera.position.y > 0);
  assert.ok(Math.abs(v.viewDistance - distance) < 1e-7);
});

// Drive one animation frame at a time so interruption tests do not depend on CPU load.
function animationClock(t) {
  let now = 0, token = 0;
  const queue = new Map();
  t.mock.method(performance, 'now', () => now);
  t.mock.method(globalThis, 'setTimeout', callback => {
    queue.set(++token, callback);
    return token;
  });
  t.mock.method(globalThis, 'clearTimeout', id => queue.delete(id));
  return ms => {
    now += ms;
    const frame = [...queue.values()];
    queue.clear();
    for (const draw of frame) draw();
  };
}

test('animated navigation glides to the same endpoint as immediate navigation', t => {
  const advance = animationClock(t);
  for (const name of ['right', 'top', 'sky', 'fit']) {
    const v = editor('orthographic'), reference = editor('orthographic');
    const pan = { mode:'pan', dx:68, dy:35, height:900 };
    v.moveCamera(pan);
    reference.moveCamera(pan);
    const start = v.cameraInfo();
    reference.navigate({ name, floorY:0, animate:false });
    v.navigate({ name, floorY:0, animate:true });
    advance(90);
    assert.ok(v.camera.position.y > 0);
    assert.notDeepEqual(v.cameraInfo(), start);
    assert.notDeepEqual(v.cameraInfo(), reference.cameraInfo());
    advance(400);
    sameView(v.cameraInfo(), reference.cameraInfo());
  }
});

test('drag gestures and explicit camera placement immediately interrupt a preset', t => {
  const advance = animationClock(t);
  const v = editor('perspective');
  v.navigate({ name:'front', floorY:0, animate:true });
  advance(70);
  const partial = v.cameraInfo();
  v.moveCamera({ mode:'orbit', dx:39, dy:19, height:900, floorY:0 });
  const manual = v.cameraInfo();
  assert.notDeepEqual(manual, partial);
  advance(400);
  sameView(v.cameraInfo(), manual);
  v.navigate({ name:'top', floorY:0, animate:true });
  advance(70);
  v.setCamera([14, 8, 17], [3, 2, 1]);
  const explicit = v.cameraInfo();
  advance(400);
  sameView(v.cameraInfo(), explicit);
});
