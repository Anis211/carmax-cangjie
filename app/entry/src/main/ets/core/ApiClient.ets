import { t, uiLanguage } from './I18n';
import { http } from '@kit.NetworkKit';
import { util } from '@kit.ArkTS';
import { MOCK_TRANSCRIPT, mockRequest } from './MockApi';

export const DEFAULT_SERVER_URL = 'http://10.0.2.2:8080';
const TIMEOUT_MS = 8000;
const STREAM_IDLE_MS = 60000;
const UNREACHABLE = t('Сервер недоступен. Проверьте адрес в настройках сервера.');
const UPLOAD_TIMEOUT_MS = 90000;

export interface User {
  name: string;
  phone: string;
}

export interface SendCodeResult {
  sent_to: string;
}

export interface VerifyResult {
  token: string;
  role?: string;
  admin_key_required: boolean;
  created: boolean;
  user: User;
}

export interface MeResult {
  authenticated: boolean;
  role?: string;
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
  PersistentStorage.persistProp('guestChatId', '');
}

async function send(method: string, path: string, body: Record<string, Object>): Promise<string> {
  const token = AppStorage.get<string>('token') ?? '';
  if (AppStorage.get<boolean>('mockApi')) {
    return mockRequest(method, path, body, token);
  }
  const headers: Record<string, string> = { 'Content-Type': 'application/json', 'Accept-Language': uiLanguage() };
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

export interface Transcription {
  transcription?: string;
}

export async function postAudio(path: string, body: ArrayBuffer, contentType: string): Promise<Transcription> {
  if (AppStorage.get<boolean>('mockApi')) {
    const canned: Transcription = { transcription: MOCK_TRANSCRIPT };
    return canned;
  }
  const token = AppStorage.get<string>('token') ?? '';
  const headers: Record<string, string> = { 'Content-Type': contentType, 'Accept-Language': uiLanguage() };
  if (token !== '') {
    headers['Authorization'] = `Bearer ${token}`;
  }
  const client = http.createHttp();
  let text: string;
  try {
    const response = await client.request(`${AppStorage.get<string>('serverUrl')}${path}`, {
      method: http.RequestMethod.POST,
      header: headers,
      extraData: body,
      expectDataType: http.HttpDataType.STRING,
      connectTimeout: TIMEOUT_MS,
      readTimeout: UPLOAD_TIMEOUT_MS
    });
    text = response.result as string;
  } catch (e) {
    throw new ApiError(UNREACHABLE, {});
  } finally {
    client.destroy();
  }
  let parsed: Record<string, Object>;
  try {
    parsed = JSON.parse(text) as Record<string, Object>;
  } catch (e) {
    throw new ApiError(UNREACHABLE, {});
  }
  if (parsed['success'] !== true) {
    throw new ApiError((parsed['error'] as string) ?? UNREACHABLE, parsed);
  }
  return parsed as Object as Transcription;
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

export const STREAM_LOST = t('Соединение прервалось, но ответ ещё готовится.');
const REFUSAL_PREVIEW_CHARS = 4096;

export interface StreamResult {
  status: number;
  payload: Record<string, Object>;
}

export function postStream(path: string, body: Record<string, Object>, timeoutMs: number,
  onProgress: (stage: string) => void): Promise<StreamResult> {
  return new Promise<StreamResult>((resolve, reject) => {
    const client = http.createHttp();
    const decoder = util.TextDecoder.create('utf-8');
    let pending = '';
    let preview = '';
    let heard = false;
    let settled = false;
    const finish = (result: StreamResult | null, error: ApiError | null): void => {
      if (settled) {
        return;
      }
      settled = true;
      client.destroy();
      if (result !== null) {
        resolve(result);
      } else {
        reject(error);
      }
    };
    const cutOff = (): void => finish(null, new ApiError(heard ? STREAM_LOST : UNREACHABLE, {}));
    client.on('headersReceive', () => {
      heard = true;
    });
    client.on('dataReceive', (chunk: ArrayBuffer) => {
      heard = true;
      const text = decoder.decodeToString(new Uint8Array(chunk), { stream: true });
      if (preview.length < REFUSAL_PREVIEW_CHARS) {
        preview += text;
      }
      pending += text;
      const frames = pending.split('\n\n');
      pending = frames.pop() ?? '';
      frames.forEach((frame: string) => {
        const lines = frame.split('\n');
        const event = lines.find((line: string) => line.startsWith('event: '))?.slice('event: '.length) ?? '';
        const data = lines.find((line: string) => line.startsWith('data: '))?.slice('data: '.length) ?? '';
        if (data === '') {
          return;
        }
        try {
          const parsed = JSON.parse(data) as Record<string, Object>;
          if (event === 'progress') {
            onProgress((parsed['stage'] as string) ?? '');
          } else if (event === 'complete') {
            finish({ status: parsed['status'] as number, payload: parsed['payload'] as Record<string, Object> }, null);
          }
        } catch (e) {
        }
      });
    });
    client.on('dataEnd', () => {
      try {
        const refused = JSON.parse(preview) as Record<string, Object>;
        finish(null, new ApiError((refused['error'] as string) ?? UNREACHABLE, refused));
      } catch (e) {
        cutOff();
      }
    });
    const token = AppStorage.get<string>('token') ?? '';
    const headers: Record<string, string> = { 'Content-Type': 'application/json', 'Accept': 'text/event-stream', 'Accept-Language': uiLanguage() };
    if (token !== '') {
      headers['Authorization'] = `Bearer ${token}`;
    }
    client.requestInStream(`${AppStorage.get<string>('serverUrl')}${path}`, {
      method: http.RequestMethod.POST,
      header: headers,
      extraData: JSON.stringify(body),
      readTimeout: timeoutMs,
      connectTimeout: TIMEOUT_MS
    }).catch(cutOff);
  });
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
    header: { 'Authorization': `Bearer ${AppStorage.get<string>('token') ?? ''}`, 'Accept': 'text/event-stream', 'Accept-Language': uiLanguage() },
    readTimeout: STREAM_IDLE_MS,
    connectTimeout: TIMEOUT_MS
  }).catch(finish);
  return () => {
    closed = true;
    client.destroy();
  };
}

export function authHeaders(): Record<string, string> {
  const token = AppStorage.get<string>('token') ?? '';
  const headers: Record<string, string> = { 'Accept-Language': uiLanguage() };
  if (token !== '') {
    headers['Authorization'] = `Bearer ${token}`;
  }
  return headers;
}

export function serverUrl(path: string): string {
  return `${AppStorage.get<string>('serverUrl')}${path}`;
}

export async function fetchBytes(path: string): Promise<ArrayBuffer> {
  const client = http.createHttp();
  try {
    const response = await client.request(serverUrl(path), {
      method: http.RequestMethod.GET,
      header: authHeaders(),
      expectDataType: http.HttpDataType.ARRAY_BUFFER,
      connectTimeout: TIMEOUT_MS,
      readTimeout: UPLOAD_TIMEOUT_MS
    });
    if (response.responseCode !== 200) {
      throw new ApiError(UNREACHABLE, {});
    }
    return response.result as ArrayBuffer;
  } finally {
    client.destroy();
  }
}
