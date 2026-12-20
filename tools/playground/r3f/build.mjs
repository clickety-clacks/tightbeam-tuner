import { build } from 'esbuild'
import { readdir, readFile, writeFile } from 'node:fs/promises'
import { join } from 'node:path'

const result = await build({
  entryPoints: ['entry.js'],
  bundle: true,
  minify: true,
  format: 'iife',
  globalName: 'Tuner',
  outfile: 'runtime.js',
  jsx: 'automatic',
  define: { 'process.env.NODE_ENV': '"production"' },
  metafile: true,
  legalComments: 'inline',
  plugins: [{
    name: 'core',
    setup(builder) {
      builder.onResolve({ filter: /^three$/ }, () => ({ path: join(process.cwd(), 'three-core.js') }))
    },
  }],
})

const packages = new Set(['@react-three/drei'])
for (const input of Object.keys(result.metafile.inputs)) {
  const match = input.match(/(?:^|\/)node_modules\/(@[^/]+\/[^/]+|[^/]+)/g)?.at(-1)
  if (match) packages.add(match.replace(/^\/?node_modules\//, ''))
}
const notices = []
for (const name of [...packages].sort()) {
  const path = join('node_modules', name)
  const filenames = (await readdir(path)).filter(file => /^(LICENSE|COPYING|NOTICE)(\.|$)/i.test(file)).sort()
  for (const file of filenames) {
    notices.push(`${name} — ${file}\n\n${(await readFile(join(path, file), 'utf8')).replace(/\r\n/g, '\n').trim()}`)
  }
}
await writeFile('scene-runtime-notices.txt', notices.join('\n\n---\n\n') + '\n')
console.log(`Built scene runtime (${result.metafile.outputs['runtime.js'].bytes} bytes)`)
