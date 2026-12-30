#!/usr/bin/env node
/**
 * Minimal launcher for DeepSeek Harness Computer Use MCP (`cua-mcp` profile).
 * Boots `@deepseek-ai/dsh-cua-mcp` directly via `@deepseek-ai/dsh-app-boot`
 * without installing the full `@deepseek-ai/dsh` CLI/UI/Office/LLM bundle.
 */
import { writeFileSync } from 'node:fs'
import { join } from 'node:path'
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

const environment = loadLayeredEnv(NAME)
const profile = loadProfile(NAME, PROFILE, INSTALL_ANCHOR, undefined, { userLayer: true })
reportSkippedBundles(NAME, profile)
const rootConfig = join(profile.dir, PROFILE_ROOT_FILENAME)
writeFileSync(rootConfig, PROFILE_ROOT_CONFIG)

const resolution = await createRuntimeResolution({ installAnchor: INSTALL_ANCHOR, profile })
reportBundlePluginWarnings(NAME, resolution)

const app = {}
let disposal
const dispose = () => (disposal ??= (async () => {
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

const profileContext = {
  name: PROFILE,
  runtimeVersion: getDshRuntimeVersion(),
  dir: profile.dir,
  patchPath: profile.patchPath,
  installAnchor: INSTALL_ANCHOR,
  startedBundles: profile.layers.map((layer) => layer.packageName),
  cwd: process.cwd(),
  home: resolveDshHome(),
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
if (!signalShutdown.signal.aborted && ctx.fiber.state === 2 && ctx.get('loader') !== undefined) {
  appReady.commit()
}
