import { rmSync, writeFileSync, readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import * as esbuild from 'esbuild';
import { build as viteBuild } from 'vite';

const root = fileURLToPath(new URL('..', import.meta.url));
const pkg = JSON.parse(readFileSync(`${root}package.json`, 'utf8'));

rmSync(`${root}dist`, { recursive: true, force: true });

await viteBuild({ configFile: `${root}client/vite.config.ts`, logLevel: 'warn' });

await esbuild.build({
  absWorkingDir: root,
  entryPoints: ['server/src/index.ts'],
  outfile: 'dist/server.js',
  bundle: true,
  platform: 'node',
  target: 'node24',
  format: 'cjs',
  minify: true,
  keepNames: true,
  legalComments: 'linked',
  define: { __APP_VERSION__: JSON.stringify(pkg.version), 'process.env.NODE_ENV': '"production"' },
  logLevel: 'warning',
});

// The development fakes must never ship: fail the build if they were bundled.
const bundle = readFileSync(`${root}dist/server.js`, 'utf8');
if (bundle.includes('dev-run') || bundle.includes('contoso.com')) {
  throw new Error('Development fakes were included in dist/server.js');
}

writeFileSync(`${root}dist/package.json`, `${JSON.stringify({
  name: pkg.name,
  version: pkg.version,
  private: true,
  type: 'commonjs',
  main: 'server.js',
  engines: { node: '>=24' },
  scripts: { start: 'node server.js' },
}, null, 2)}\n`);

console.log('Built dist/server.js, dist/package.json and dist/public');
