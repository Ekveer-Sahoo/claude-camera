import { expect, mock, test } from 'claude-code/testing'
import type { On } from 'claude-code'

const BAND = {
  plugin: 'iphone-camera',
  component: 'AbovePrompt',
  props: {
    hasSurvey: false,
    isCollapsed: false,
    isWorking: false,
    maxRows: 10,
    bodyColumns: 80,
    scroll: { offset: 0, bodyRows: 10 },
    view: {},
  },
} as const

const RAN = {
  exitCode: 0,
  stdout: '',
  stderr: '',
  isStdoutTruncated: false,
  isStderrTruncated: false,
}

const PHOTO = '/Users/me/Pictures/claude-iphone-cam/iPhone-19700101-000000.jpg'

const TAKEN = {
  ok: true,
  path: PHOTO,
  width: 4032,
  height: 3024,
  device: 'iPhone Camera',
  model: 'iPhone16,2',
}

const REFUSED = {
  ok: false,
  code: 'camera-denied',
  message: 'Camera access is off for iPhone camera.',
}

// Nothing sits beneath the plugin in a test: these hooks stand for the Mac.
// Files are a map, and the helper app "answers" by writing its result file
// when `open` starts it, as the real one does.
const mac = (on: On, answer: object | ((argv: string[]) => object)) => {
  const files: Record<string, string> = {}
  const runs: string[][] = []
  const filled: string[] = []
  const toasts: string[] = []

  mock.env(on, { HOME: '/Users/me' })
  mock.store(on)
  mock.clock(on)
  on('process.hookEnv', () => ({ value: { CLAUDE_PLUGIN_DATA: '/data' } }))
  on('fs.exists', (_, e) => ({ value: e.path in files }))
  on('fs.read', (_, e) => ({ value: files[e.path] ?? `the text of ${e.path}` }))
  on('fs.write', (_, e) => {
    files[e.path] = e.text

    return { value: undefined }
  })
  on('process.run', (_, e) => {
    const argv = [...e.argv]
    const result = argv[argv.indexOf('--result') + 1]
    const built = argv[argv.indexOf('-o') + 1]

    runs.push(argv)

    if (argv[0] === '/usr/bin/open' && result !== undefined) {
      files[result] = JSON.stringify(
        typeof answer === 'function' ? answer(argv) : answer,
      )
    }

    if (argv[0] === '/usr/bin/swiftc' && built !== undefined) {
      files[built] = 'the built helper'
    }

    return { value: RAN }
  })
  on('prompt.fill', (_, e) => {
    filled.push(e.text)

    return { isFilled: true }
  })
  on('ui.toast', (_, e) => {
    toasts.push(e.text)

    return { value: undefined }
  })

  return { files, runs, filled, toasts }
}

// A command as the person typed it at the prompt.
const typed = (args: string) =>
  ({
    command: 'iphone-camera',
    args,
    origin: { kind: 'composer' },
    presentation: { isFullscreen: false, columns: 80 },
  }) as const

const ranOf = (runs: string[][], command: string) =>
  runs.filter(argv => argv[0] === command)

test('the button takes a photo and puts it in the prompt', async ($, on) => {
  const seen = mac(on, TAKEN)

  for (const surface of ['terminal', 'desktop'] as const) {
    const ui = await $.ui.mount({ ...BAND, surface })

    await ui.press({ key: 'shoot' })
    await ui.unmount()
  }

  expect(seen.filled).toEqual([`@${PHOTO} `, `@${PHOTO} `])
  expect(seen.toasts[0]).toBe(
    'Photo from iPhone 15 Pro Max added to the prompt (4032x3024)',
  )

  // The helper app is built and signed once, then started through `open`,
  // which is what makes macOS ask for the camera under the helper's own name.
  expect(ranOf(seen.runs, '/usr/bin/swiftc').length).toBe(1)
  expect(ranOf(seen.runs, '/usr/bin/codesign').length).toBe(1)
  const opened = ranOf(seen.runs, '/usr/bin/open')[0] ?? []
  const out = opened[opened.indexOf('--out') + 1] ?? ''

  // By default the phone's own camera screen takes the photo (`import`).
  expect(opened.slice(0, 8)).toEqual([
    '/usr/bin/open',
    '-W',
    '-n',
    '-a',
    '/data/iPhoneCamera.app',
    '--args',
    'import',
    '--out',
  ])
  // Named by the local time, so the test reads its shape, not its hour.
  expect(
    /^\/Users\/me\/Pictures\/claude-iphone-cam\/iPhone-\d{8}-\d{6}\.jpg$/.test(out),
  ).toBe(true)
  expect(opened.slice(9)).toEqual(['--result', '/data/last-capture.json'])
})

test('/iphone-camera keeps the question beside the photo', async ($, on) => {
  const seen = mac(on, TAKEN)
  const ran = await $.command.run(typed('which connector is this?'))

  expect(seen.filled).toEqual([`@${PHOTO} which connector is this?`])
  expect(ran.text).toBe(
    `Photo from iPhone 15 Pro Max added to the prompt (4032x3024). Press Enter to send it.\n${PHOTO}`,
  )
})

test('a refused camera says so and adds nothing', async ($, on) => {
  const seen = mac(on, REFUSED)
  const ran = await $.command.run(typed(''))

  expect(ran.text).toBe('iPhone camera: Camera access is off for iPhone camera.')
  expect(seen.filled).toEqual([])
})

test('the band stays out when the button is switched off', { options: { button: false } }, async ($, on) => {
  mac(on, TAKEN)

  const ui = await $.ui.mount({ ...BAND, surface: 'desktop' })

  expect(await ui.find({ type: 'Button' })).toBeUndefined()
  await ui.unmount()
})

test('a webcam shot the camera refuses is taken again its own way', { options: { mode: 'instant' } }, async ($, on) => {
  const REJECTED = {
    ok: false,
    code: 'exception',
    message: 'The camera refused the photo: a size it does not offer',
  }
  const seen = mac(on, argv => (argv.includes('--plain') ? TAKEN : REJECTED))
  const ran = await $.command.run(typed(''))
  const opened = ranOf(seen.runs, '/usr/bin/open')

  expect(opened.map(argv => argv.includes('--plain'))).toEqual([false, true])
  expect(opened.map(argv => argv.includes('capture'))).toEqual([true, true])
  expect(seen.filled).toEqual([`@${PHOTO} `])
  expect(ran.text?.startsWith('Photo from iPhone 15 Pro Max added')).toBe(true)
})


test('every page of a scan goes into the prompt', async ($, on) => {
  const pages = [PHOTO, PHOTO.replace('.jpg', '-2.jpg')]
  const seen = mac(on, { ...TAKEN, paths: pages })

  await $.command.run(typed('summarise this'))

  expect(seen.filled).toEqual([`@${pages[0]} @${pages[1]} summarise this`])
})

test('a photo given up on the phone adds nothing', async ($, on) => {
  const seen = mac(on, { ok: false, code: 'cancelled', message: 'No photo was added.' })
  const ran = await $.command.run(typed(''))

  expect(ran.text).toBe('iPhone camera: No photo was added.')
  expect(seen.filled).toEqual([])
})
