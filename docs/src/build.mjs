// Renders each page in docs/src to docs/images at 2x with headless Chrome.
import { execFileSync } from 'node:child_process'
import { fileURLToPath } from 'node:url'
import path from 'node:path'
const here = path.dirname(fileURLToPath(import.meta.url))
const chrome = process.env.CHROME ?? '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome'
const shots = { banner: [1600, 720], flow: [1600, 800], button: [1400, 340], iphone: [1400, 1030] }
for (const [name, [w, h]] of Object.entries(shots)) {
  execFileSync(chrome, ['--headless=new', '--disable-gpu', '--hide-scrollbars', '--force-device-scale-factor=2',
    `--window-size=${w},${h}`, `--screenshot=${path.join(here, '..', 'images', (name === 'banner' ? 'claude-camera-banner' : name) + '.png')}`,
    '--default-background-color=00000000', `file://${path.join(here, name + '.html')}`], { stdio: 'ignore' })
  console.log('rendered', name)
}
