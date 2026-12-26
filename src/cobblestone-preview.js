// A local preview can be supplied for offline use before pack indexing finishes.
// Source builds draw the three faces here without embedding any game textures.
const local = import.meta.glob('./cobblestone-preview.png', {
  eager: true, query: '?inline', import: 'default',
});

function stoneBlock() {
  const canvas = document.createElement('canvas');
  canvas.width = canvas.height = 64;
  const ctx = canvas.getContext('2d');
  function face(x, y, a, b, c, d, light) {
    ctx.setTransform(a, b, c, d, x, y);
    ctx.fillStyle = 'hsl(220 4% ' + (light - 16) + '%)';
    ctx.fillRect(0, 0, 32, 32);
    for (let row = 0; row < 4; row++) {
      for (let i = 0; i < 4; i++) {
        const shade = light + ((row * 5 + i * 7) % 13) - 6;
        ctx.fillStyle = 'hsl(220 4% ' + shade + '%)';
        const left = i * 11 - 5 * (row % 2);
        const start = Math.max(0, left);
        if (start < 32) ctx.fillRect(start, row * 8, Math.min(32, left + 10) - start, 7);
      }
    }
  }
  face(32, 2, 0.9, 0.45, -0.9, 0.45, 73);
  face(3.2, 16.4, 0.9, 0.45, 0, 0.96, 55);
  face(32, 30.8, 0.9, -0.45, 0, 0.96, 39);
  return canvas.toDataURL('image/png');
}

export default local['./cobblestone-preview.png'] ?? stoneBlock();
