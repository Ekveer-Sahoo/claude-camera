import { atom, read, update } from 'claude-code'
import type { EngineInterface, PluginOptions, Register } from 'claude-code'

import type { Phone } from '../types'

const COMMAND = 'iphone-camera'
const DEFAULT_FOLDER = '~/Pictures/claude-iphone-cam'

const busy = atom({ plugin: 'iphone-camera', key: 'busy' } as const, null)
const phones = atom({ plugin: 'iphone-camera', key: 'phones' } as const, [])
const chosen = atom({ plugin: 'iphone-camera', key: 'chosen' } as const, null)

// The model ids phones report, for the label a person reads. One that is not
// here is shown by its id.
const NAMES: Record<string, string> = {
  'iPhone11,2': 'iPhone XS',
  'iPhone11,4': 'iPhone XS Max',
  'iPhone11,6': 'iPhone XS Max',
  'iPhone11,8': 'iPhone XR',
  'iPhone12,1': 'iPhone 11',
  'iPhone12,3': 'iPhone 11 Pro',
  'iPhone12,5': 'iPhone 11 Pro Max',
  'iPhone12,8': 'iPhone SE (2nd gen)',
  'iPhone13,1': 'iPhone 12 mini',
  'iPhone13,2': 'iPhone 12',
  'iPhone13,3': 'iPhone 12 Pro',
  'iPhone13,4': 'iPhone 12 Pro Max',
  'iPhone14,2': 'iPhone 13 Pro',
  'iPhone14,3': 'iPhone 13 Pro Max',
  'iPhone14,4': 'iPhone 13 mini',
  'iPhone14,5': 'iPhone 13',
  'iPhone14,6': 'iPhone SE (3rd gen)',
  'iPhone14,7': 'iPhone 14',
  'iPhone14,8': 'iPhone 14 Plus',
  'iPhone15,2': 'iPhone 14 Pro',
  'iPhone15,3': 'iPhone 14 Pro Max',
  'iPhone15,4': 'iPhone 15',
  'iPhone15,5': 'iPhone 15 Plus',
  'iPhone16,1': 'iPhone 15 Pro',
  'iPhone16,2': 'iPhone 15 Pro Max',
  'iPhone17,1': 'iPhone 16 Pro',
  'iPhone17,2': 'iPhone 16 Pro Max',
  'iPhone17,3': 'iPhone 16',
  'iPhone17,4': 'iPhone 16 Plus',
  'iPhone17,5': 'iPhone 16e',
}

/** A phone named by its owner says so; one still called "iPhone" goes by model. */
export const labelOf = (name: string, model: string): string => {
  const own = name.replace(/ Camera$/, '').trim()
  const isGeneric = own === '' || own === 'iPhone' || own === 'iPad'

  return isGeneric ? (NAMES[model] ?? model) : own
}

/** A local `20261121-144027` for the file's name. */
export const stampOf = (ms: number): string => {
  const at = new Date(ms)
  const two = (n: number) => String(n).padStart(2, '0')
  const day = `${at.getFullYear()}${two(at.getMonth() + 1)}${two(at.getDate())}`
  const time = `${two(at.getHours())}${two(at.getMinutes())}${two(at.getSeconds())}`

  return `${day}-${time}`
}

/** The prompt's mention of a file: what the engine attaches when it is sent. */
export const mentionOf = (path: string): string =>
  /\s/.test(path) ? `@"${path}"` : `@${path}`

// FNV-1a over the helper's sources: the same text builds once, wherever the
// mod's folder is copied to. A rebuild would make macOS ask for the camera
// again, so it happens only when the sources change.
const fingerprint = (text: string): string => {
  let hash = 0x811c9dc5

  for (let i = 0; i < text.length; i += 1) {
    hash = Math.imul(hash ^ text.charCodeAt(i), 0x01000193) >>> 0
  }

  return hash.toString(16)
}

const tail = (text: string): string =>
  text.trim().split('\n').slice(-6).join('\n')

type Helper = { app: string; bin: string; data: string; stamp: string }
type Shot = { paths: string[]; width: number; height: number; label: string }

// How the photo is taken: on the phone's own camera screen, or at once with
// the phone as a webcam; `plain` is the webcam with the camera's defaults.
type How = 'phone' | 'instant' | 'plain'
type Outcome =
  | { shot: Shot; error?: undefined }
  | { error: string; shot?: undefined }

type Answer = {
  ok?: unknown
  code?: unknown
  message?: unknown
  path?: unknown
  paths?: unknown
  width?: unknown
  height?: unknown
  device?: unknown
  model?: unknown
  devices?: unknown
}

const parse = (text: string): Answer => {
  try {
    const value: unknown = JSON.parse(text)

    return typeof value === 'object' && value !== null ? value : {}
  } catch {
    return {}
  }
}

const text = (value: unknown, otherwise = ''): string =>
  typeof value === 'string' ? value : otherwise

const count = (value: unknown): number =>
  typeof value === 'number' ? value : 0

// One photo at a time: the phone has one camera session to give.
let isShooting = false

const pinnedOf = (options: PluginOptions): string => text(options['device']).trim()

const howOf = (options: PluginOptions): How =>
  text(options['mode']) === 'instant' ? 'instant' : 'phone'

const sizeOf = (shot: Shot): string =>
  shot.width > 0 ? `${shot.width}x${shot.height}` : 'saved'

async function helperAt($: EngineInterface): Promise<Helper> {
  const data = (await $.process.hookEnv())['CLAUDE_PLUGIN_DATA']

  if (data === undefined) {
    throw new Error('This session gave the mod no folder to keep its helper in.')
  }

  const app = `${data}/iPhoneCamera.app`

  return {
    app,
    bin: `${app}/Contents/MacOS/iphone-snap`,
    data,
    stamp: `${data}/helper.stamp`,
  }
}

async function sources($: EngineInterface) {
  const swift = `${$.plugin.root}/helper/iphone-snap.swift`
  const code = await $.fs.read(swift)
  const plist = await $.fs.read(`${$.plugin.root}/helper/Info.plist`)

  return { swift, plist, want: fingerprint(`${code}\n${plist}`) }
}

async function isBuilt($: EngineInterface, at: Helper, want: string): Promise<boolean> {
  return (
    (await $.fs.exists(at.bin)) &&
    (await $.fs.exists(at.stamp)) &&
    (await $.fs.read(at.stamp)) === want
  )
}

// macOS shows its camera prompt only for an app it launched itself, with its
// own usage line: the session's own process is refused with nobody asked. So
// the helper is built once as a small app in the mod's data folder, signed
// for this Mac alone, and started with `open`.
async function ready($: EngineInterface): Promise<Helper> {
  const at = await helperAt($)
  const from = await sources($)

  if (await isBuilt($, at, from.want)) {
    return at
  }

  await update($, busy, () => 'Setting up the iPhone camera (first time only)...')
  await $.fs.write(`${at.app}/Contents/Info.plist`, from.plist)
  await $.process.run(['/bin/mkdir', '-p', `${at.app}/Contents/MacOS`])

  const built = await $.process.run(
    ['/usr/bin/swiftc', '-O', from.swift, '-o', at.bin],
    { timeoutMs: 300_000 },
  )

  if (built.exitCode !== 0) {
    const lacksTools = /xcode-select|developer path|xcrun: error/i.test(built.stderr)

    throw new Error(
      lacksTools
        ? 'The iPhone camera needs the Xcode Command Line Tools. Run `xcode-select --install` in a terminal, then try again.'
        : `The iPhone camera helper did not build:\n${tail(built.stderr)}`,
    )
  }

  const signed = await $.process.run(['/usr/bin/codesign', '--force', '--sign', '-', at.app])

  if (signed.exitCode !== 0) {
    throw new Error(`The iPhone camera helper could not be signed:\n${tail(signed.stderr)}`)
  }

  await $.fs.write(at.stamp, from.want)

  return at
}

async function folderOf($: EngineInterface, options: PluginOptions): Promise<string> {
  const set = text(options['folder']).trim() || DEFAULT_FOLDER

  if (set === '~' || set.startsWith('~/')) {
    return `${(await $.env.get('HOME')) ?? ''}${set.slice(1)}`
  }

  if (set.startsWith('/')) {
    return set.replace(/\/+$/, '') || '/'
  }

  return `${await $.session.root()}/${set.replace(/\/+$/, '')}`
}

// Looks for phones only once the helper exists: listing asks nobody anything,
// but building it is left to the first photo.
async function refresh($: EngineInterface): Promise<void> {
  try {
    const at = await helperAt($)
    const from = await sources($)

    if (!(await isBuilt($, at, from.want))) {
      return
    }

    const listed = await $.process.run([at.bin, 'list'])
    const devices = parse(listed.stdout).devices
    const found: Phone[] = (Array.isArray(devices) ? devices : []).flatMap(
      (one: { id?: unknown; name?: unknown; model?: unknown }) => {
        const id = text(one.id)
        const model = text(one.model)

        return id === '' ? [] : [{ id, model, label: labelOf(text(one.name), model) }]
      },
    )

    if (JSON.stringify(found) !== JSON.stringify(await read($, phones))) {
      await update($, phones, () => found)
    }

    const saved = await $.store.get('device')

    if (typeof saved === 'string' && saved !== (await read($, chosen))) {
      await update($, chosen, () => saved)
    }
  } catch {
    // The band keeps its one button; the next photo says what is wrong.
  }
}

// Starts the helper app once and reads what it answered.
async function snap(
  $: EngineInterface,
  at: Helper,
  out: string,
  device: string,
  how: How,
): Promise<Answer> {
  const result = `${at.data}/last-capture.json`
  // On the phone, the helper's window comes to the front for the review; the
  // webcam shot has nothing to show and stays behind (`-g`).
  const argv =
    how === 'phone'
      ? ['/usr/bin/open', '-W', '-n', '-a', at.app, '--args', 'import']
      : ['/usr/bin/open', '-W', '-n', '-g', '-a', at.app, '--args', 'capture']

  argv.push('--out', out, '--result', result)

  if (device !== '') {
    argv.push('--device', device)
  }

  if (how === 'plain') {
    argv.push('--plain')
  }

  await $.fs.write(result, '')
  // The person takes their time on the phone: the longest a command may run.
  await $.process.run(argv, { timeoutMs: 600_000 })

  // The helper writes its answer as it exits; `open` can return a moment
  // sooner. The wait is a host command's, so it costs the hook nothing.
  let written = await $.fs.read(result)

  for (let i = 0; i < 8 && written === ''; i += 1) {
    await $.process.run(['/bin/sleep', '0.25'])
    written = await $.fs.read(result)
  }

  return parse(written)
}

async function shoot(
  $: EngineInterface,
  options: PluginOptions,
  wanted?: string,
): Promise<Outcome> {
  if (isShooting) {
    return { error: 'A photo is already being taken.' }
  }

  isShooting = true

  try {
    const at = await ready($)
    const how = howOf(options)
    const known = await read($, phones)
    // The phone the band names: the one asked for, pinned or picked, else the
    // first found. With none known yet, the helper's window asks.
    const device =
      wanted?.trim() || pinnedOf(options) || (await read($, chosen)) || known[0]?.id || ''
    const out = `${await folderOf($, options)}/iPhone-${stampOf(await $.clock.now())}.jpg`

    await update($, busy, () =>
      how === 'phone'
        ? 'Take the photo on your iPhone, then confirm it on the Mac...'
        : 'Taking a photo with the iPhone...',
    )

    const first = await snap($, at, out, device, how)
    // The webcam refused the size or format chosen for it: once more with its
    // own defaults, which it always takes.
    const answer =
      how === 'instant' && first.code === 'exception'
        ? await snap($, at, out, device, 'plain')
        : first

    if (answer.ok !== true) {
      return {
        error: text(
          answer.message,
          'The iPhone camera did not answer. Wake the iPhone and try again.',
        ),
      }
    }

    const saved = (Array.isArray(answer.paths) ? answer.paths : []).filter(
      (one): one is string => typeof one === 'string' && one !== '',
    )

    return {
      shot: {
        paths: saved.length > 0 ? saved : [text(answer.path, out)],
        width: count(answer.width),
        height: count(answer.height),
        label: labelOf(text(answer.device), text(answer.model)),
      },
    }
  } catch (error) {
    return { error: error instanceof Error ? error.message : String(error) }
  } finally {
    isShooting = false
    await update($, busy, () => null)
    await refresh($)
  }
}

async function addToPrompt($: EngineInterface, shot: Shot, note: string): Promise<boolean> {
  const filled = await $.prompt.fill({
    text: `${shot.paths.map(mentionOf).join(' ')} ${note}`,
    mode: 'insert',
  })

  return filled.isFilled
}

async function press($: EngineInterface, options: PluginOptions): Promise<void> {
  const taken = await shoot($, options)

  if (taken.error !== undefined) {
    $.ui.toast(`iPhone camera: ${taken.error}`, { timeoutMs: 10_000 })

    return
  }

  const isAdded = await addToPrompt($, taken.shot, '')

  $.ui.toast(
    isAdded
      ? `Photo from ${taken.shot.label} added to the prompt (${sizeOf(taken.shot)})`
      : `Photo saved to ${taken.shot.paths.join(', ')}`,
  )
}

// Moves to the next phone found, and remembers it for later sessions.
async function cycle($: EngineInterface): Promise<void> {
  const list = await read($, phones)
  const picked = await read($, chosen)
  const now = list.findIndex(one => one.id === picked)
  const following = list[(Math.max(now, 0) + 1) % Math.max(list.length, 1)]

  if (following === undefined) {
    return
  }

  await update($, chosen, () => following.id)
  await $.store.set('device', following.id)
}

export const register: Register = (on, options) => {
  on('session.start', async ($, e, next) => {
    // A reload mid-photo would leave the band saying so for good.
    await update($, busy, () => null)
    await $.command.register({
      name: COMMAND,
      description: "Take a photo with your iPhone's camera and add it to the prompt",
      argumentHint: '[what to ask about it]',
    })
    await $.tool.register({
      name: 'take_photo',
      description:
        "Gets a photo from the user's iPhone, which is connected to this Mac by cable or nearby. The iPhone opens its camera screen and the user frames, shoots and confirms the photo, then may crop it on the Mac, so the call can take a minute or more and the user may cancel it. Returns the saved file's path (several for a scanned document): read it to see the photo. Use it only when the user asks for a photo from their iPhone, or asks you to look at something through it.",
      inputSchema: {
        type: 'object',
        properties: {
          device: {
            type: 'string',
            description:
              'Optional. Part of the name or model of the iPhone to use when several are connected, such as "iPhone16,2". Leave it out for the one the user picked.',
          },
        },
        additionalProperties: false,
      },
      isDeferred: false,
    })
    await refresh($)

    return next(e)
  })

  on('command.run', { command: 'iphone-camera' }, async ($, e) => {
    const taken = await shoot($, options)

    if (taken.error !== undefined) {
      return { text: `iPhone camera: ${taken.error}`, isTextDisplayOnly: true }
    }

    const isAdded = await addToPrompt($, taken.shot, e.args.trim())
    const said = isAdded
      ? `Photo from ${taken.shot.label} added to the prompt (${sizeOf(taken.shot)}). Press Enter to send it.`
      : 'Photo taken.'

    return { text: `${said}\n${taken.shot.paths.join('\n')}`, isTextDisplayOnly: true }
  })

  // After the permission check, so the person is asked before the camera is
  // used on the model's word.
  on('tool.run', { tool: 'mcp__iphone-camera__take_photo' }, async ($, e) => {
    const taken = await shoot($, options, text(e['device']))

    if (taken.error !== undefined) {
      return { deny: taken.error }
    }

    return {
      result: `Photo taken with the ${taken.shot.label} and saved (${sizeOf(taken.shot)} pixels). Read ${taken.shot.paths.length > 1 ? 'these files' : 'this file'} to see it:\n${taken.shot.paths.join('\n')}`,
    }
  })

  on('ui.render', { component: 'AbovePrompt' }, async ($, e, next) => {
    if (options['button'] === false || e.props.hasSurvey) {
      return next(e)
    }

    const { Box, Button, Text } = $.ui.resolve(e)
    const doing = await read($, busy)

    if (doing !== null) {
      return (
        <Box>
          <Text dimColor>{doing}</Text>
        </Box>
      )
    }

    const list = await read($, phones)
    const picked = await read($, chosen)
    const current = list.find(one => one.id === picked) ?? list[0]
    const canSwitch =
      pinnedOf(options) === '' && list.length > 1 && current !== undefined

    return (
      <Box>
        {/* A press has ten seconds and a photo can take longer: the handler
            starts the work and returns, and the band's line says how it goes. */}
        <Button
          key="shoot"
          label="iPhone camera"
          onPress={() => {
            void press($, options)
          }}
        />
        {canSwitch && <Text dimColor> {current.label} </Text>}
        {canSwitch && (
          <Button key="switch" plain label="switch" onPress={() => cycle($)} />
        )}
      </Box>
    )
  })
}
