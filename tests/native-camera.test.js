import assert from 'node:assert/strict';
import { test } from 'node:test';
import * as THREE from 'three';
import { OrbitControls } from 'three/addons/controls/OrbitControls.js';
import { NativeViewport } from '../src/native-geometry.js';

function viewport(size = [9, 6, 5], aspect = 1.6) {
  const view = Object.create(NativeViewport.prototype);
  const min = [12, 8, -17];
  view.build = {bounds: {min, size, max: min.map((n, i) => n + size[i] - 1)}};
  view.invalidate = () => {};
  view.camera = view.perspectiveCamera = new THREE.PerspectiveCamera(35, aspect);
  view.orthographicCamera = new THREE.OrthographicCamera(-aspect, aspect, 1, -1);
  view.controls = new OrbitControls(view.camera);
  Object.assign(view.controls, {minDistance: .75, maxDistance: 4_000_000, minZoom: 1e-6, maxZoom: 4});
  view.frame('angled');
  return view;
}

function near(actual, expected, epsilon = 1e-8) {
  assert.ok(Math.abs(actual - expected) <= epsilon, actual + ' != ' + expected);
}

function screen(view, point, height) {
  view.camera.updateMatrixWorld();
  const ndc = point.clone().project(view.camera);
  return new THREE.Vector2(ndc.x * view.perspectiveCamera.aspect, -ndc.y).multiplyScalar(height / 2);
}

for (const projection of ['perspective', 'orthographic']) {
  test(projection + ' orbit and pan preserve scale, zoom changes scale in place', () => {
    const v = viewport(), height = 840;
    v.frame('isometric', projection);
    const initial = v.viewDistance;
    const target = v.controls.target.clone(), before = v.camera.position.clone();
    v.moveCamera({mode:'orbit', dx:30, dy:-100, height});
    near(v.viewDistance, initial);
    near(v.controls.target.distanceTo(target), 0);
    assert.ok(v.camera.position.y < before.y);
    const p = screen(v, target, height);
    v.moveCamera({mode:'pan', dx:57, dy:-113, height});
    const motion = screen(v, target, height).sub(p);
    near(motion.x, 57);
    near(motion.y, -113);
    near(v.viewDistance, initial);
    v.moveCamera({mode:'zoom', amount:Math.log(1.2)});
    near(v.viewDistance, initial * 1.2);
    v.setProjection(projection === 'perspective' ? 'orthographic' : 'perspective');
    near(v.viewDistance, initial * 1.2);
  });
  test(projection + ' level view keeps heading, target and scale', () => {
    const v = viewport();
    v.frame('angled', projection);
    const initial = v.viewDistance, distance = v.controls.getDistance(), target = v.controls.target.clone();
    const heading = v.camera.position.clone().sub(target).setY(0).normalize();
    v.rotateToPreset('level');
    assert.equal(v.projection, projection);
    near(v.controls.target.distanceTo(target), 0);
    near(v.camera.position.y, target.y);
    near(v.camera.position.clone().sub(target).normalize().distanceTo(heading), 0);
    near(v.viewDistance, initial);
    near(v.controls.getDistance(), distance);
  });
}

test('sky looks up above the floor without cropping corners of wide, tall, or single-block builds', () => {
  for (const size of [[9,6,5], [104,2,3], [5,169,5], [1,1,1]]) {
    for (const aspect of [.85, 1.6, 2.2]) {
      const v = viewport(size, aspect);
      v.frame('isometric');
      v.rotateToPreset('sky');
      const { min, max } = v.build.bounds;
      assert.equal(v.projection, 'perspective');
      assert.ok(v.camera.position.y > min[1]);
      near(v.camera.getWorldDirection(new THREE.Vector3()).y, Math.sin(8 * Math.PI / 180));
      for (const x of [min[0], max[0] + 1]) for (const y of [min[1], max[1] + 1]) for (const z of [min[2], max[2] + 1]) {
        const corner = screen(v, new THREE.Vector3(x, y, z), 2);
        assert.ok(Math.abs(corner.x) < aspect && Math.abs(corner.y) < 1);
      }
    }
  }
});

test('replay blocks gestures and sky; malformed events never corrupt the camera', () => {
  const v = viewport(), initial = v.cameraInfo();
  v.moveCamera({mode:'orbit', dx:NaN, dy:7, height:900});
  v.moveCamera({mode:'pan', dx:-1, dy:3, height:0});
  v.moveCamera({mode:'zoom', amount:Infinity});
  v.replaying = true;
  v.moveCamera({mode:'orbit', dx:5, dy:7, height:900});
  v.rotateToPreset('sky');
  assert.deepEqual(v.cameraInfo(), initial);
});
