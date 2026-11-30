import * as os from 'os'
import * as fs from 'fs'
import axios, { AxiosResponse } from 'axios'
import { isBalena, nativeServiceAction, nativePowerAction } from './platform'

export function getBalenaDeviceName(
  env: NodeJS.ProcessEnv = process.env
): string | null {
  return env.SOUND_DEVICE_NAME?.trim() || null
}

export function getDefaultRouteInterface(routeTable: string): string | null {
  const routes = routeTable
    .trim()
    .split('\n')
    .slice(1)
    .map(line => line.trim().split(/\s+/))
    .filter(fields => fields.length >= 7 && fields[1] === '00000000' && (parseInt(fields[3], 16) & 1) !== 0)
    .sort((a, b) => parseInt(a[6], 10) - parseInt(b[6], 10))

  return routes[0]?.[0] ?? null
}

export function getDefaultRouteIPAddress(): string | null {
  let routeTable: string
  try {
    routeTable = fs.readFileSync('/proc/net/route', 'utf8')
  } catch (_error) {
    return null
  }

  const interfaceName = getDefaultRouteInterface(routeTable)
  const addresses = interfaceName ? os.networkInterfaces()[interfaceName] ?? [] : []
  return addresses.find(address => !address.internal && address.family === 'IPv4')?.address ?? null
}

export function getIPAddresses(): string[] {
  let networkInterfaces: object = os.networkInterfaces()
  let addresses: string[] = Object.keys(networkInterfaces)
    .filter(i => i.includes('wlan') || i.includes('eth'))
    .map(i => networkInterfaces[i])
    .flat()
    .filter(i => !i.internal && i.family === 'IPv4')
    .map(i => i.address)

  return addresses
}

export function getIPAddress(): string | null {
  return getIPAddresses()[0] ?? null
}

export function restartBalenaService(service: string): Promise<any> {
  return executeBalenaServiceAction(service, 'restart')
}

export function startBalenaService(service: string): Promise<any> {
  return executeBalenaServiceAction(service, 'start')
}

export function stopBalenaService(service: string): Promise<any> {
  return executeBalenaServiceAction(service, 'stop')
}

// On balenaOS this talks to the balena supervisor; natively it maps to systemd units.
function executeBalenaServiceAction(service: string, action: 'start' | 'stop' | 'restart'): Promise<any> {
  if (!isBalena()) {
    return nativeServiceAction(service, action).catch((error: Error) => console.log(error.message))
  }
  try {
    let url: string = `${process.env.BALENA_SUPERVISOR_ADDRESS}/v2/applications/${process.env.BALENA_APP_ID}/${action}-service?apikey=${process.env.BALENA_SUPERVISOR_API_KEY}`
    return axios.post(url, { serviceName: service })
  } catch (error) {
    console.log(error.message)
    return Promise.reject(error.message)
  }
}

export async function rebootDevice(): Promise<AxiosResponse<any> | { status: string }> {
  if (!isBalena()) {
    await nativePowerAction('reboot')
    return { status: 'OK' }
  }
  return axios.post(`${process.env.BALENA_SUPERVISOR_ADDRESS}/v1/reboot?apikey=${process.env.BALENA_SUPERVISOR_API_KEY}`)
}

export async function shutdownDevice(): Promise<AxiosResponse<any> | { status: string }> {
  if (!isBalena()) {
    await nativePowerAction('poweroff')
    return { status: 'OK' }
  }
  return axios.post(`${process.env.BALENA_SUPERVISOR_ADDRESS}/v1/shutdown?apikey=${process.env.BALENA_SUPERVISOR_API_KEY}`)
}

// balena: restart the application's services. native: restart the whole balena-sound target.
export async function restartDevice(): Promise<AxiosResponse<any> | { status: string }> {
  if (!isBalena()) {
    await nativeServiceAction('stack', 'restart')
    return { status: 'OK' }
  }
  return axios.post(`${process.env.BALENA_SUPERVISOR_ADDRESS}/v1/restart?apikey=${process.env.BALENA_SUPERVISOR_API_KEY}`, { appId: process.env.BALENA_APP_ID })
}

