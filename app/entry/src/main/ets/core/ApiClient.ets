import { http } from '@kit.NetworkKit';
import { util } from '@kit.ArkTS';
import { mockRequest } from './MockApi';
import { CartLine } from './Models';

export const DEFAULT_SERVER_URL = 'http://10.0.2.2:8080';
const TIMEOUT_MS = 8000;
const STREAM_IDLE_MS = 60000;
const UNREACHABLE = 'Сервер недоступен. Проверьте адрес в настройках сервера.';

export interface User {
  name: string;
  phone: string;
}

export interface SendCodeResult {
  sent_to: string;
}

export interface VerifyResult {
  token: string;
  admin_key_required: boolean;
  created: boolean;
  user: User;
}

export interface MeResult {
  authenticated: boolean;
  user: User | null;
  admin_elevated: boolean;
}

export class ApiError extends Error {
  data: Record<string, Object>;

  constructor(message: string, data: Record<string, Object>) {
    super(message);
    this.data = data;
  }
}

export function setupStorage(): void {
  PersistentStorage.persistProp('serverUrl', DEFAULT_SERVER_URL);
  PersistentStorage.persistProp('mockApi', false);
  PersistentStorage.persistProp('token', '');
  PersistentStorage.persistProp('colorMode', -1);
  AppStorage.setOrCreate('cart', [] as CartLine[]);
}

async function send(method: string, path: string, body: Record<string, Object>): Promise<string> {
  const token = AppStorage.get<string>('token') ?? '';
  if (AppStorage.get<boolean>('mockApi')) {
    return mockRequest(method, path, body, token);
  }
  const headers: Record<string, string> = { 'Content-Type': 'application/json' };
  if (token !== '') {
    headers['Authorization'] = `Bearer ${token}`;
  }
  const client = http.createHttp();
  try {
    const response = await client.request(`${AppStorage.get<string>('serverUrl')}${path}`, {
      method: method as http.RequestMethod,
      header: headers,
      extraData: method === 'GET' ? undefined : JSON.stringify(body),
      expectDataType: http.HttpDataType.STRING,
      connectTimeout: TIMEOUT_MS,
      readTimeout: TIMEOUT_MS
    });
    return response.result as string;
  } catch (e) {
    throw new ApiError(UNREACHABLE, {});
  } finally {
    client.destroy();
  }
}

export async function api<T>(method: string, path: string, body: Record<string, Object> = {}): Promise<T> {
  let parsed: Record<string, Object>;
  try {
    parsed = JSON.parse(await send(method, path, body)) as Record<string, Object>;
  } catch (e) {
    throw e instanceof ApiError ? e : new ApiError(UNREACHABLE, {});
  }
  if (parsed['success'] !== true) {
    throw new ApiError((parsed['error'] as string) ?? UNREACHABLE, parsed);
  }
  return parsed as Object as T;
}

export function enter(home: string, user: User): void {
  AppStorage.setOrCreate('userName', user.name);
  AppStorage.setOrCreate('home', home);
}

export async function signOut(): Promise<void> {
  try {
    await api<Object>('POST', '/api/auth/logout');
  } catch (e) {
  }
  AppStorage.setOrCreate('token', '');
  AppStorage.setOrCreate('home', 'Landing');
}

export function openStream(path: string, onEvent: (name: string) => void, onEnd: () => void): () => void {
  if (AppStorage.get<boolean>('mockApi')) {
    return () => {
    };
  }
  const client = http.createHttp();
  const decoder = util.TextDecoder.create('utf-8');
  let pending = '';
  let closed = false;
  const finish = () => {
    if (!closed) {
      closed = true;
      client.destroy();
      onEnd();
    }
  };
  client.on('dataReceive', (chunk: ArrayBuffer) => {
    pending += decoder.decodeToString(new Uint8Array(chunk), { stream: true });
    const frames = pending.split('\n\n');
    pending = frames.pop() ?? '';
    frames.forEach((frame: string) => {
      const line = frame.split('\n').find((part: string) => part.startsWith('event: '));
      if (line !== undefined) {
        onEvent(line.slice('event: '.length));
      }
    });
  });
  client.on('dataEnd', finish);
  client.requestInStream(`${AppStorage.get<string>('serverUrl')}${path}`, {
    method: http.RequestMethod.GET,
    header: { 'Authorization': `Bearer ${AppStorage.get<string>('token') ?? ''}`, 'Accept': 'text/event-stream' },
    readTimeout: STREAM_IDLE_MS,
    connectTimeout: TIMEOUT_MS
  }).catch(finish);
  return () => {
    closed = true;
    client.destroy();
  };
}
