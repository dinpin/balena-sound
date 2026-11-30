import { isBalena } from './platform'

// Minimal surface of balena-sdk used by the supervisor
export interface BalenaSdkLike {
  models: {
    device: {
      tags: { set(uuid: string, key: string, value: string): Promise<void> }
      configVar: { set(uuid: string, key: string, value: string): Promise<void> }
    }
  }
}

let sdk: BalenaSdkLike | null | undefined

// balena-sdk is only loaded on balenaOS with an API key. On native (DietPi)
// installs it returns null, which avoids loading a large module on small boards.
export function getBalenaSdk(): BalenaSdkLike | null {
  if (sdk !== undefined) {
    return sdk
  }
  if (!isBalena() || !process.env.BALENA_API_KEY) {
    sdk = null
    return sdk
  }
  const { getSdk } = require('balena-sdk')
  const instance = getSdk({ apiUrl: 'https://api.balena-cloud.com/' })
  instance.auth.logout()
  instance.auth.loginWithToken(process.env.BALENA_API_KEY)
  sdk = instance as BalenaSdkLike
  return sdk
}
