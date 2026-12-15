import { util } from '@kit.ArkTS';
import { resourceManager } from '@kit.LocalizationKit';
import { User } from './ApiClient';

export const MOCK_CODE = '123456';
export const MOCK_TRANSCRIPT = 'Нужны передние тормозные колодки';
const MOCK_TOKEN = 'mock-token';
const ADMIN_PHONE = '+77011000004';

const knownUsers: Map<string, User> = new Map<string, User>([
  ['+77011000001', { name: 'Айгүл Смагулова', phone: '+77011000001' }],
  [ADMIN_PHONE, { name: 'Администратор', phone: ADMIN_PHONE }]
]);
let signedIn: User | null = null;
let elevated = false;

interface Reply {
  success: boolean;
  error?: string;
  field?: string;
  code_still_valid?: boolean;
  sent_to?: string;
  token?: string;
  admin_key_required?: boolean;
  created?: boolean;
  authenticated?: boolean;
  user?: User | null;
  admin_elevated?: boolean;
  urls?: string[];
}

function reply(body: Reply): string {
  return JSON.stringify(body);
}

function verify(body: Record<string, Object>): string {
  const phone = (body['phone'] as string) ?? '';
  if (body['code'] !== MOCK_CODE) {
    return reply({ success: false, error: 'Неверный код.' });
  }
  let user = knownUsers.get(phone);
  const created = user === undefined;
  if (user === undefined) {
    const name = ((body['name'] as string) ?? '').trim();
    if (name.length < 2) {
      return reply({ success: false, error: 'Укажите имя.', field: 'name', code_still_valid: true });
    }
    user = { name: name, phone: phone };
    knownUsers.set(phone, user);
  }
  signedIn = user;
  elevated = false;
  const admin = phone === ADMIN_PHONE;
  return reply({
    success: true, token: MOCK_TOKEN, admin_key_required: admin, created: created, user: user
  });
}

function fixture(path: string): string | undefined {
  const name = path.split('?')[0].replace(/^\/api\//, '').replace(/\//g, '_');
  try {
    const resources = AppStorage.get<resourceManager.ResourceManager>('resources') as resourceManager.ResourceManager;
    return util.TextDecoder.create('utf-8').decodeToString(resources.getRawFileContentSync(`mock/${name}.json`));
  } catch (e) {
    return undefined;
  }
}

export function mockRequest(method: string, path: string, body: Record<string, Object>, token: string): string {
  const session = token === MOCK_TOKEN ? signedIn : null;
  if (path === '/api/auth/sign-in' || path === '/api/auth/send-code') {
    const phone = (body['phone'] as string) ?? '';
    return reply({ success: true, sent_to: `${phone.slice(0, 2)}******${phone.slice(-4)}` });
  }
  if (path === '/api/auth/verify-code') {
    return verify(body);
  }
  if (path === '/api/auth/me') {
    return reply(session === null ? { success: true, authenticated: false, user: null } :
      { success: true, authenticated: true, user: session, admin_elevated: elevated });
  }
  if (path === '/api/auth/admin-key') {
    elevated = session !== null && session.phone === ADMIN_PHONE && ((body['key'] as string) ?? '') !== '';
    return elevated ? reply({ success: true }) : reply({ success: false, error: 'Неверный ключ.' });
  }
  if (path === '/api/auth/logout') {
    signedIn = null;
    return reply({ success: true });
  }
  if (path === '/api/images/bulk-upload') {
    const images = (body['images'] as string[]) ?? [];
    return reply({ success: true, urls: images.map((_: string, index: number) => `mock-image-${index + 1}`) });
  }
  const canned = fixture(path);
  if (canned !== undefined) {
    return canned;
  }
  return method === 'GET' ? reply({ success: false, error: `${method} ${path} нет в MockApi.` }) :
    reply({ success: true });
}
