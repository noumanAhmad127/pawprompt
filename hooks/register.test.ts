import { expect, mock, test } from 'claude-code/testing'

test('the pet file follows the session: running, needs, ready, blocked', async ($, on) => {
  let saved = { status: '', title: '' }
  const clock = mock.clock(on)
  on('command.register', () => ({ value: { command: 'pet' } }))
  on('session.info', () => ({ value: { transcriptPath: '', platform: 'windows' } }))
  on('session.id', () => ({ value: 's1' }))
  on('session.cwd', () => ({ value: 'C:/work/shop' }))
  on('env.get', (_, e) => ({ value: e.name === 'USERPROFILE' ? 'C:/T' : undefined }))
  on('fs.stat', () => ({ deny: 'missing' }))
  on('process.run', () => ({
    value: { exitCode: 0, stdout: '', stderr: '', isStdoutTruncated: false, isStderrTruncated: false },
  }))
  on('fs.write', (_, e) => {
    saved = JSON.parse(e.text)
    return { value: undefined }
  })
  on('session.start', (_, e) => ({ cwd: e.cwd }))
  on('session.state', (_, e) => ({ status: e.status }))
  on('turn.complete', () => ({ text: '' }))

  const end = { answer: '', durationMs: 1, isAborted: false, turnId: 't' }

  await $.session.start({ cwd: '/', surface: 'desktop', isInteractive: true })
  await $.session.state({ status: 'busy' })
  await clock.settle()
  expect(saved.status).toBe('running')

  await $.session.state({ status: 'waiting', waitingFor: 'permission prompt' })
  await clock.settle()
  expect(saved.status).toBe('needs')

  await $.turn.complete({ ...end, reason: 'answer' })
  await $.session.state({ status: 'idle' })
  await clock.settle()
  expect(saved.status).toBe('ready')

  await $.turn.complete({ ...end, reason: 'error' })
  await clock.settle()
  expect(saved.status).toBe('blocked')
})

test('/pet <name> picks a pet by folder, and an unknown name lists them', async ($, on) => {
  const writes: Record<string, string> = {}
  mock.clock(on)
  on('command.register', () => ({ value: { command: 'pet' } }))
  on('session.info', () => ({ value: { transcriptPath: '', platform: 'windows' } }))
  on('session.id', () => ({ value: 's1' }))
  on('session.cwd', () => ({ value: 'C:/work/shop' }))
  on('env.get', (_, e) => ({ value: e.name === 'USERPROFILE' ? 'C:/H' : undefined }))
  on('fs.stat', () => ({ deny: 'missing' }))
  on('fs.list', (_, e) =>
    e.path.includes('.codex')
      ? { value: [{ name: 'Robo', kind: 'dir' as const, size: 0, mtimeMs: 0, isLink: false }] }
      : /[\\/]pets$/.test(e.path) && !/^C:[\\/]H[\\/]/.test(e.path)
        ? { value: [{ name: 'Shipped', kind: 'dir' as const, size: 0, mtimeMs: 0, isLink: false }] }
        : { deny: 'missing' },
  )
  on('process.run', () => ({
    value: { exitCode: 0, stdout: '', stderr: '', isStdoutTruncated: false, isStderrTruncated: false },
  }))
  on('fs.write', (_, e) => {
    writes[e.path.split(/[\\/]/).pop() ?? ''] = e.text
    return { value: undefined }
  })
  on('session.start', (_, e) => ({ cwd: e.cwd }))
  await $.session.start({ cwd: '/', surface: 'desktop', isInteractive: true })

  const run = (args: string) =>
    $.command.run({ command: 'pet', args } as Parameters<typeof $.command.run>[0])

  expect((await run('../nope')).text).toMatch(/You have: cat, Robo, Shipped/)
  expect(writes.pet).toBe(undefined)
  await run('robo')
  expect(writes.pet).toBe('C:\\H\\.codex\\pets\\Robo')
  await run('cat')
  expect(writes.pet).toBe('cat')
})

test('words said to the pet are submitted once, and are not lost when refused', async ($, on) => {
  let saved = { unsent: '', folder: '', link: '' }
  let isStopped = false
  let box = ''
  let say: string | undefined
  const sent: string[] = []
  const clock = mock.clock(on)
  on('command.register', () => ({ value: { command: 'pet' } }))
  on('session.info', () => ({ value: { transcriptPath: '', platform: 'windows' } }))
  on('session.id', () => ({ value: 's1' }))
  on('session.cwd', () => ({ value: 'C:/work/shop' }))
  on('env.get', (_, e) => ({ value: e.name === 'USERPROFILE' ? 'C:/H' : e.name === 'CLAUDE_CODE_HOST_SESSION_ID' ? 'local_a-1' : undefined }))
  on('fs.stat', (_, e) =>
    e.path.endsWith('.say') && say !== undefined
      ? { value: { kind: 'file' as const, size: 1, mtimeMs: 0, isLink: false } }
      : { deny: 'missing' },
  )
  on('fs.read', () => ({ value: say ?? '' }))
  on('fs.remove', () => {
    say = undefined
    return { value: undefined }
  })
  on('process.run', () => ({
    value: { exitCode: 0, stdout: '', stderr: '', isStdoutTruncated: false, isStderrTruncated: false },
  }))
  on('fs.write', (_, e) => {
    saved = JSON.parse(e.text)
    return { value: undefined }
  })
  on('prompt.fill', (_, e) => {
    box = e.text
    return { isFilled: true }
  })
  on('prompt.submit', (_, e) => {
    if (isStopped) return { drop: 'the session was stopped' }
    sent.push(e.text)
    return { text: e.text }
  })
  on('session.start', (_, e) => ({ cwd: e.cwd }))
  on('turn.complete', () => ({ text: '' }))

  await $.session.start({ cwd: '/', surface: 'desktop', isInteractive: true })
  await clock.settle()
  expect(saved.folder).toBe('shop')
  expect(saved.link).toBe('claude://claude.ai/epitaxy/local_a-1')

  say = JSON.stringify({ text: 'too old', at: Date.now() - 120_000 })
  await clock.advance(1000)
  expect(sent.length).toBe(0)

  say = JSON.stringify({ text: ' hello there ', at: Date.now() })
  await clock.advance(3000)
  expect(sent.join()).toBe('hello there')
  expect(saved.unsent).toBe('')
  // After a Stop, Claude Code refuses plugins until the person sends something: the words must not be lost.
  isStopped = true
  say = JSON.stringify({ text: 'carry on', at: Date.now() })
  await clock.advance(1000)
  await clock.settle()
  expect(sent.includes('carry on')).toBe(false)
  expect(box).toBe('carry on')
  expect(saved.unsent).toMatch(/message box/)
})
