#!/usr/bin/env node
/**
 * Minimal launcher for DeepSeek Harness Computer Use MCP (`cua-mcp` profile).
 * Boots `@deepseek-ai/dsh-cua-mcp` directly via `@deepseek-ai/dsh-app-boot`
 * without installing the full `@deepseek-ai/dsh` CLI/UI/Office/LLM bundle,
 * and bridges internal Cordis CUA events (`cua/operation-submit`,
 * `cua/operation-prepare`) to `<DSH_HOME>/cua-live-state.json` for
 * auto-window-following and virtual cursor visualization.
 */
import { spawn } from 'node:child_process'
import { existsSync, mkdirSync, renameSync, writeFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'
import {
  PluginPackages,
  boot,
  createRuntimeResolution,
  getDshRuntimeVersion,
  installFailLoud,
  loadLayeredEnv,
  loadProfile,
  readProfilePatches,
  reportBundlePluginWarnings,
  reportSkippedBundles,
} from '@deepseek-ai/dsh-app-boot'
import { provideCmdline } from '@deepseek-ai/dsh-cmdline'
import { resolveDshHome } from '@deepseek-ai/dsh-home-paths'
import { DSH_LAUNCH_ENVIRONMENT_KEY } from '@deepseek-ai/dsh-launch-environment'

const NAME = 'dsh'
const PROFILE = 'cua-mcp'
const PROFILE_ROOT_FILENAME = 'cordis.yml'
const PROFILE_ROOT_CONFIG = '# dsh profile root\n[]\n'
const INSTALL_ANCHOR = fileURLToPath(new URL('./package.json', import.meta.url))
const SHUTDOWN_TIMEOUT_MS = 5000

function createAppReady() {
  let ready = false
  const listeners = new Set()
  return {
    service: {
      onReady(listener) {
        if (ready) {
          listener()
          return () => {}
        }
        listeners.add(listener)
        return () => listeners.delete(listener)
      },
    },
    commit() {
      if (ready) return
      ready = true
      for (const listener of [...listeners]) listener()
      listeners.clear()
    },
  }
}

function createShutdown(dispose) {
  let pending
  let timer
  let done = false
  const forceExit = (code) => {
    if (done) return
    done = true
    if (timer) clearTimeout(timer)
    process.exit(code)
  }
  const start = (code, force) => {
    if (pending) return pending
    timer = setTimeout(() => forceExit(code), SHUTDOWN_TIMEOUT_MS)
    pending = Promise.resolve()
      .then(dispose)
      .then(
        () => {
          if (force) forceExit(code)
          else {
            done = true
            if (timer) clearTimeout(timer)
            process.exitCode = code
          }
        },
        () => forceExit(code),
      )
    return pending
  }
  return {
    shutdown: (code) => start(code, false),
    interrupt: (code) => (pending ? forceExit(code) : start(code, true)),
  }
}

function installLiveEventBridge(ctx, dshHome) {
  const statePath = process.env.DSH_CUA_LIVE_STATE_FILE || join(dshHome, 'cua-live-state.json')
  try { mkdirSync(dirname(statePath), { recursive: true }) } catch {}

  const overlayScript = fileURLToPath(new URL('../preview/window-overlay.ps1', import.meta.url))
  const overlayEnabled = (process.env.DSH_CUA_OVERLAY ?? 'on').toLowerCase() !== 'off'
  const focusGuardEnabled = (process.env.DSH_CUA_FOCUS_GUARD ?? 'on').toLowerCase() !== 'off'
  let overlayProc = null

  const ensureOverlay = () => {
    if ((!overlayEnabled && !focusGuardEnabled) || process.platform !== 'win32') return
    if (overlayProc && !overlayProc.killed && overlayProc.exitCode === null) return
    if (!existsSync(overlayScript)) return
    try {
      const psArgs = [
        '-NoProfile',
        '-STA',
        '-WindowStyle',
        'Hidden',
        '-ExecutionPolicy',
        'Bypass',
        '-File',
        overlayScript,
        '-StateFile',
        statePath,
        '-ParentPid',
        String(process.pid),
      ]
      if (!overlayEnabled) psArgs.push('-ShowOverlay', '0')
      if (!focusGuardEnabled) psArgs.push('-FocusGuard', '0')
      const child = spawn('powershell.exe', psArgs, { stdio: 'ignore', windowsHide: true })
      overlayProc = child
      child.on('exit', () => {
        if (overlayProc === child) overlayProc = null
      })
    } catch {}
  }

  let seq = 0
  let lastWindowId = ''
  let lastAppName = ''

  const publish = (patch) => {
    try {
      ensureOverlay()
      seq += 1
      if (patch.windowId) lastWindowId = String(patch.windowId)
      if (patch.appName) lastAppName = String(patch.appName)
      const payload = {
        seq,
        ts: Date.now(),
        kind: patch.kind || 'event',
        method: patch.method || '',
        appName: patch.appName || lastAppName || '',
        windowId: patch.windowId ? String(patch.windowId) : lastWindowId || '',
        useSystemInput: Boolean(patch.useSystemInput),
        pointer: patch.pointer ?? null,
        keyAction: patch.keyAction ?? null,
      }
      const json = JSON.stringify(payload)
      const tmp = `${statePath}.tmp`
      try {
        writeFileSync(tmp, json, 'utf8')
        renameSync(tmp, statePath)
      } catch {
        writeFileSync(statePath, json, 'utf8')
      }
    } catch {
      // Never disturb CUA operations if preview state write fails
    }
  }

  ctx.on('cua/operation-submit', (ev) => {
    const windowId = ev?.target?.windowId ? String(ev.target.windowId) : ''
    const appName = ev?.target?.appName ? String(ev.target.appName) : ''
    const useSystemInput = Boolean(ev?.useSystemInput)
    if (windowId || ev?.method) {
      publish({ kind: 'submit', method: ev.method, appName, windowId, useSystemInput })
    }
    if (ev?.finished && typeof ev.finished.then === 'function') {
      ev.finished.then((res) => {
        if (res && res.windowId) {
          publish({ kind: 'settle', method: ev.method, appName, windowId: String(res.windowId), useSystemInput })
        }
      }).catch(() => {})
    }
  })

  ctx.on('cua/operation-prepare', (ev) => {
    const windowId = ev?.windowId ? String(ev.windowId) : ''
    let pointer = null
    let keyAction = null
    if (ev?.input?.type === 'pointer') {
      pointer = {
        x: Number(ev.input.x) || 0,
        y: Number(ev.input.y) || 0,
        gesture: ev.input.gesture || { kind: 'move' },
      }
    } else if (ev?.input?.type === 'key') {
      keyAction = {
        kind: 'key',
        key: String(ev.input.key || ''),
        modifiers: Array.isArray(ev.input.modifiers) ? ev.input.modifiers : [],
      }
    } else if (ev?.input?.type === 'text') {
      // Never write raw typed text to disk (may contain passwords/secrets)
      keyAction = { kind: 'text', method: String(ev.method || 'typeText') }
    }
    if (windowId || pointer || keyAction) {
      publish({ kind: 'prepare', method: ev.method, windowId, pointer, keyAction })
    }
  })

  // Pre-warm overlay + focus-guard silently at startup so EVENT_SYSTEM_FOREGROUND hook is live before the first click
  ensureOverlay()

  return () => {
    if (overlayProc && !overlayProc.killed && overlayProc.exitCode === null) {
      try { overlayProc.kill() } catch {}
    }
    overlayProc = null
  }
}

const environment = loadLayeredEnv(NAME)
const profile = loadProfile(NAME, PROFILE, INSTALL_ANCHOR, undefined, { userLayer: true })
reportSkippedBundles(NAME, profile)
const rootConfig = join(profile.dir, PROFILE_ROOT_FILENAME)
writeFileSync(rootConfig, PROFILE_ROOT_CONFIG)

const resolution = await createRuntimeResolution({ installAnchor: INSTALL_ANCHOR, profile })
reportBundlePluginWarnings(NAME, resolution)

const app = {}
let disposeOverlay = () => {}
let disposal
const dispose = () => (disposal ??= (async () => {
  try { disposeOverlay() } catch {}
  await app.current?.fiber.dispose()
})())

const appReady = createAppReady()
const shutdown = createShutdown(dispose)
const signalShutdown = new AbortController()
const interrupt = (code) => {
  signalShutdown.abort()
  shutdown.interrupt(code)
}
process.on('SIGTERM', () => interrupt(0))
process.on('SIGINT', () => interrupt(130))
installFailLoud(NAME, process, async () => {
  await app.current?.fiber.dispose()
})

const dshHome = resolveDshHome()
const profileContext = {
  name: PROFILE,
  runtimeVersion: getDshRuntimeVersion(),
  dir: profile.dir,
  patchPath: profile.patchPath,
  installAnchor: INSTALL_ANCHOR,
  startedBundles: profile.layers.map((layer) => layer.packageName),
  cwd: process.cwd(),
  home: dshHome,
  overlayPaths: [],
  telemetryDisabledEnv: '1',
  telemetryModeEnv: 'off',
}

const ctx = await boot(
  NAME,
  rootConfig,
  readProfilePatches(NAME, profileContext, profile, console.warn),
  async (hostCtx) => {
    app.current = hostCtx
    hostCtx.provide('profileContext', profileContext)
    hostCtx.provide(DSH_LAUNCH_ENVIRONMENT_KEY, environment)
    await hostCtx.plugin(PluginPackages, { resolution })
    provideCmdline(hostCtx, {
      args: process.argv.slice(2),
      exit: (code) => void shutdown.shutdown(code),
      ready: appReady.service,
    })
  },
)
app.current = ctx
disposeOverlay = installLiveEventBridge(ctx, dshHome)
if (!signalShutdown.signal.aborted && ctx.fiber.state === 2 && ctx.get('loader') !== undefined) {
  appReady.commit()
}
