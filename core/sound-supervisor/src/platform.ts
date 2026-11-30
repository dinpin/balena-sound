import * as fs from 'fs'
import { execFile } from 'child_process'

// The supervisor runs either as a balena container (BALENA_SUPERVISOR_ADDRESS is set)
// or natively on a systemd host such as DietPi.
export function isBalena(env: NodeJS.ProcessEnv = process.env): boolean {
  return Boolean(env.BALENA_SUPERVISOR_ADDRESS)
}

export const NATIVE_UNIT_PREFIX = 'balena-sound-'

// balena service name ("multiroom-client") -> systemd unit ("balena-sound-multiroom-client.service")
export function nativeUnitName(service: string): string {
  // "stack" is the whole balena-sound target (all enabled services)
  if (service === 'stack') {
    return 'balena-sound.target'
  }
  return `${NATIVE_UNIT_PREFIX}${service}.service`
}

export function getDeviceUuid(env: NodeJS.ProcessEnv = process.env): string | null {
  if (env.BALENA_DEVICE_UUID) {
    return env.BALENA_DEVICE_UUID
  }
  try {
    const id = fs.readFileSync('/etc/machine-id', 'utf8').trim()
    // balena UUIDs are 32 hex chars, same as machine-id
    return id || null
  } catch (_error) {
    return null
  }
}

function systemctl(args: string[]): Promise<{ stdout: string }> {
  return new Promise((resolve, reject) => {
    execFile('systemctl', args, (error, stdout, stderr) => {
      if (error) {
        reject(new Error(`systemctl ${args.join(' ')} failed: ${stderr || error.message}`))
      } else {
        resolve({ stdout })
      }
    })
  })
}

export async function nativeServiceAction(service: string, action: 'start' | 'stop' | 'restart'): Promise<void> {
  // --no-block: the supervisor must not wait for slow units (and may be restarted itself)
  await systemctl([action, '--no-block', nativeUnitName(service)])
}

export async function nativePowerAction(action: 'reboot' | 'poweroff'): Promise<void> {
  await systemctl([action, '--no-block'])
}
