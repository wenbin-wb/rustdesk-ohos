// Turn `devecocli ui layout --format json` into flat "x y text" lines, so a check can locate a
// control by its label instead of taking a screenshot and reading it.
//
//   node tools/ui-probe.js tree            every node's text and centre
//   node tools/ui-probe.js find <pattern>  only matching nodes
//   node tools/ui-probe.js tap <pattern>   tap the first node whose text matches
//
// Bounds are [x1, y1, x2, y2]; the centre is what a tap wants.
//
// The device comes from --device / DEVICE_SERIAL / the single connected device, in that order:
// hard-coding a serial means the probe stops working the moment the session moves to another
// machine, which is exactly when a handover wants it.
const { execFileSync } = require('child_process');

const cli = process.platform === 'win32'
  ? (process.env.DEVECO_CLI || 'devecocli.cmd')
  : 'devecocli';

const args = process.argv.slice(2);
const deviceFlag = args.indexOf('--device');
let device = process.env.DEVICE_SERIAL || '';
if (deviceFlag >= 0) {
  device = args[deviceFlag + 1] || '';
  args.splice(deviceFlag, 2);
}

// One connected device is the normal case; with none or several, devecocli says so itself.
const deviceArgs = device ? ['--device', device] : [];

const raw = execFileSync(cli, ['ui', 'layout', '--format', 'json', ...deviceArgs],
  { encoding: 'utf8', maxBuffer: 64 * 1024 * 1024, shell: true });

// The tool prints a progress line before the JSON.
const start = raw.indexOf('[');
const end = raw.lastIndexOf(']');
if (start < 0 || end < 0) { console.error('no layout returned'); process.exit(1); }
const root = JSON.parse(raw.slice(start, end + 1));

const rows = [];
(function walk(n) {
  if (!n) return;
  if (n.text && n.bounds) {
    const b = n.bounds;
    rows.push({
      text: n.text,
      x: Math.round((b[0] + b[2]) / 2),
      y: Math.round((b[1] + b[3]) / 2)
    });
  }
  (n.children || []).forEach(walk);
})(root[0]);

const action = args[0] || 'tree';
const pattern = args[1];

if (action === 'tap') {
  if (!pattern) { console.error('tap needs a pattern'); process.exit(1); }
  const hit = rows.find((r) => r.text.includes(pattern));
  if (!hit) { console.error(`no node matched '${pattern}'`); process.exit(1); }
  execFileSync(cli, ['ui', 'click', String(hit.x), String(hit.y), ...deviceArgs],
    { encoding: 'utf8', shell: true });
  console.log(`tapped "${hit.text}" at ${hit.x},${hit.y}`);
  process.exit(0);
}

const list = action === 'find' && pattern
  ? rows.filter((r) => r.text.includes(pattern))
  : rows;

for (const r of list) {
  console.log(`${String(r.x).padEnd(6)} ${String(r.y).padEnd(6)} ${r.text}`);
}
