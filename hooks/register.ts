import type { EngineInterface, Register, SessionState } from 'claude-code'

// Windows runs no scripts at all by default; RemoteSigned, for this process alone, lets the plugin's own file run.
// Paths travel by environment variable, so a space in them needs no escaping here.
const LAUNCH =
  'Start-Process powershell.exe -WindowStyle Hidden -ArgumentList ' +
  `('-NoProfile -ExecutionPolicy RemoteSigned -STA -File "{0}"' -f $env:PET_SCRIPT)`

let dir = ''
let file = ''
let state: SessionState['status'] = 'idle'
let outcome: 'ready' | 'blocked' | undefined
let title = ''
let folder = ''
let link = '' // opens this session in the desktop app
let active = 0 // when the person last spoke to it
let unsent = '' // why the last words said to the pet were not sent, for it to show
let isHearing = false
let detail = ''
let at = 0
let queue: Promise<unknown> = Promise.resolve()

// Each queued write reads the values as it runs, so the last one is always current.
const save = ($: EngineInterface) => {
  if (!file) return
  queue = queue
    .then(() => {
      const status =
        state === 'waiting' ? 'needs' : state === 'busy' ? 'running' : (outcome ?? 'idle')
      return $.fs.write(file, JSON.stringify({ status, title, detail, at, folder, link, active, unsent }))
    })
    .catch(() => {})
}

const launch = ($: EngineInterface) =>
  $.process.run(['powershell.exe', '-NoProfile', '-Command', LAUNCH], {
    env: { PET_DIR: dir, PET_SCRIPT: `${$.plugin.root}/pet.ps1` },
  })

const isHidden = ($: EngineInterface) =>
  $.fs.stat(`${dir}/off`).then(
    () => true,
    () => false,
  )

// A folder under any root is a pet, named by the folder as in Codex. The last root ships with the plugin.
const findPets = async ($: EngineInterface) => {
  const home = await $.env.get('USERPROFILE')
  const codex = (await $.env.get('CODEX_HOME')) || `${home}/.codex`
  const pets = [{ name: 'cat', choice: 'cat' }]
  for (const root of [`${home}/.claude/pets`, `${codex}/pets`, `${$.plugin.root}/pets`]) {
    for (const entry of await $.fs.list(root).catch(() => [])) {
      if (entry.kind !== 'dir') continue
      pets.push({ name: entry.name, choice: `${root}/${entry.name}`.replaceAll('/', '\\') })
    }
  }
  return pets
}

const show = async ($: EngineInterface) => {
  if (await isHidden($)) await $.fs.remove(`${dir}/off`)
  await launch($) // a second window sees the first and exits
}

// What the person typed or said to the pet waits in a .say file beside the state file.
const hear = async ($: EngineInterface) => {
  const path = file.replace(/json$/, 'say')
  if (!file || isHearing) return
  isHearing = true
  try {
    if (!(await $.fs.stat(path).then(() => true, () => false))) return
    const said = JSON.parse(await $.fs.read(path))
    await $.fs.remove(path)
    // An old one was meant for a session that has since closed and been reopened.
    if (typeof said.text !== 'string' || !said.text.trim() || !(Date.now() - said.at < 60_000)) return
    const text = said.text.trim().slice(0, 5000)
    title = text.replace(/\s+/g, ' ').slice(0, 80)
    active = Date.now()
    unsent = ''
    const refuse = async (why: string) => {
      // After a Stop, Claude Code takes nothing from a plugin until the person sends something.
      const { isFilled } = await $.prompt.fill({ text, mode: 'append' }).catch(() => ({ isFilled: false }))
      unsent = isFilled
        ? 'Your words are in the message box. Press Enter to send them.'
        : `That was not sent: ${why}. Type a message in the app first, then press Talk.`
      at = Date.now()
      save($)
    }
    void $.prompt.submit({ text, asUser: true }).then(
      sent => (sent.drop === undefined ? undefined : refuse(sent.drop)),
      () => refuse('something went wrong'),
    )
  } finally {
    isHearing = false
  }
}

export const register: Register = on => {
  on('session.start', async ($, e, next) => {
    await $.command.register({
      name: 'pet',
      description: 'Show or hide the desktop pet, or switch to another one',
      argumentHint: '[name]',
    })
    // shortcut: the window is WPF, so Windows only; port pet.ps1 when a Mac needs it.
    if ((await $.session.info()).platform === 'windows') {
      dir = `${await $.env.get('USERPROFILE')}/.claude/pet-state`
      file = `${dir}/${await $.session.id()}.json`
      const host = (await $.env.get('CLAUDE_CODE_HOST_SESSION_ID')) ?? ''
      if (/^local_[\w-]+$/.test(host)) link = `claude://claude.ai/epitaxy/${host}`
      const cwd = await $.session.cwd()
      // A session without a folder works in a scratch one, whose name says nothing.
      folder = cwd.includes('scratch-workspaces') ? '' : (cwd.split(/[\\/]/).pop() ?? '')
      active = Date.now()
      save($)
      $.clock.every(1000, () => void hear($).catch(() => {}))
      $.clock.every(10_000, () => save($)) // the pet ignores a session silent for 35 s
      if (!(await isHidden($))) void launch($).catch(() => $.ui.toast('The pet could not start.'))
    }

    return next(e)
  })

  on('command.run', { command: 'pet' }, async ($, e) => {
    if (!dir) return { text: 'The desktop pet needs Windows.' }
    const wanted = e.args.trim()
    if (wanted) {
      const pets = await findPets($)
      const pick = pets.find(pet => pet.name.toLowerCase() === wanted.toLowerCase())
      if (!pick) {
        const names = pets.map(pet => pet.name).join(', ')
        return { text: `No pet called "${wanted}". You have: ${names}. Add more in ~/.claude/pets.` }
      }
      await $.fs.write(`${dir}/pet`, pick.choice)
      await show($)
      return { text: `Your pet is now ${pick.name}.` }
    }
    if (await isHidden($)) {
      await show($)
      return { text: 'Pet shown.' }
    }
    await $.fs.write(`${dir}/off`, '')
    return { text: 'Pet hidden. Run /pet to bring it back.' }
  })

  on('prompt.submit', ($, e, next) => {
    // Commands and engine notices are not what the person asked for.
    if (!/^\s*[/<]/.test(e.text)) {
      title = e.text.trim().replace(/\s+/g, ' ').slice(0, 80) || title
      active = Date.now()
    }
    return next(e)
  })

  on('turn.start', ($, e, next) => {
    if (!e.agentId) {
      outcome = undefined
      detail = 'Thinking'
      save($)
    }
    return next(e)
  })

  on('tool.call', ($, e, next) => {
    const said = 'description' in e ? e.description : undefined
    detail = (typeof said === 'string' && said ? said : e.tool).slice(0, 80)
    save($)
    return next(e)
  })

  on('turn.complete', ($, e, next) => {
    if (!e.agentId) {
      outcome = e.reason === 'answer' ? 'ready' : e.reason === 'aborted' ? undefined : 'blocked'
      at = Date.now()
      save($)
    }
    return next(e)
  })

  on('session.state', ($, e, next) => {
    state = e.status
    save($)
    return next(e)
  })

  on('session.end', async ($, e, next) => {
    // After /clear the process goes on, and so does its file.
    if (e.reason !== 'clear' && file) {
      const gone = file
      file = ''
      await queue
      await $.fs.remove(gone).catch(() => {})
    }
    return next(e)
  })
}
