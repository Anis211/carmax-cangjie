import { http } from '@kit.NetworkKit';
import { util } from '@kit.ArkTS';
import { ApiError } from './ApiClient';

const UPLOAD_TIMEOUT_MS = 600000;
const CONNECT_TIMEOUT_MS = 8000;
const UNREACHABLE = 'Сервер недоступен. Проверьте адрес в настройках сервера.';

export function submissionKey(): string {
  return util.generateRandomUUID(false);
}

export function withQuery(path: string, pairs: [string, string][]): string {
  const parts = pairs.filter((pair: [string, string]) => pair[1] !== '')
    .map((pair: [string, string]) => `${pair[0]}=${encodeURIComponent(pair[1])}`);
  return parts.length === 0 ? path : `${path}?${parts.join('&')}`;
}

export async function putBytes<T>(path: string, body: ArrayBuffer, contentType: string): Promise<T> {
  const token = AppStorage.get<string>('token') ?? '';
  const client = http.createHttp();
  let text: string;
  try {
    const response = await client.request(`${AppStorage.get<string>('serverUrl')}${path}`, {
      method: http.RequestMethod.PUT,
      header: { 'Content-Type': contentType, 'Authorization': `Bearer ${token}` },
      extraData: body,
      expectDataType: http.HttpDataType.STRING,
      connectTimeout: CONNECT_TIMEOUT_MS,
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
  return parsed as Object as T;
}

export function errorText(e: Object): string {
  return e instanceof ApiError ? e.message : UNREACHABLE;
}

const VENDOR_LABELS: Map<string, string> = new Map<string, string>([
  ['rossko', 'Rossko'], ['alatrade', 'Alatrade'], ['shatem', 'Shatem'], ['autotrade', 'Autotrade']
]);
const ORDER_STATE_LABELS: Map<string, string> = new Map<string, string>([
  ['pending', 'Запрос · не закуплено'], ['ordered', 'Заказано у поставщика'], ['in_transit', 'В пути'],
  ['partial', 'Частично получено'], ['received', 'Получено']
]);
const PAYMENT_LABELS: Map<string, string> = new Map<string, string>([
  ['unpaid', 'Не оплачено'], ['partial', 'Частично оплачено'], ['paid', 'Оплачено'], ['visit', 'В счёте ремонта']
]);
const ORIGIN_LABELS: Map<string, string> = new Map<string, string>([
  ['cart', 'Корзина'], ['maxibot', 'Maxibot'], ['admin', 'Администратор'], ['repair', 'Ремонтный центр'],
  ['unknown', 'Источник не записан']
]);
const LINE_LABELS: Map<string, string> = new Map<string, string>([
  ['pending', 'Запрос · не закуплено'], ['ordered', 'Заказано у поставщика'], ['shipped', 'В пути'],
  ['received', 'Получено'], ['installed', 'Установлено']
]);
const CARD_STATUS_LABELS: Map<string, string> = new Map<string, string>([
  ['awaiting_intake', 'Ожидает приёмки'], ['late_intake', 'Опаздывает к записи'], ['inspection', 'Осмотр и диагностика'],
  ['awaiting_delivery', 'Деталь в пути'], ['sourcing', 'Подбор деталей'], ['planned', 'Работы запланированы'],
  ['working', 'Работа выполняется'], ['quality_check', 'Проверка качества'],
  ['handover', 'Клиент уведомлён — ожидает выдачи']
]);
const ENTRY_LABELS: Map<string, string> = new Map<string, string>([
  ['assigned', 'Назначено'], ['in_progress', 'В работе'], ['paused', 'Приостановлено'], ['completed', 'Завершено']
]);

export function vendorLabel(code: string): string {
  return code === '' ? 'Источник не указан' : (VENDOR_LABELS.get(code.toLowerCase()) ?? code);
}

export function orderStateLabel(state: string): string {
  return ORDER_STATE_LABELS.get(state) ?? state;
}

export function paymentLabel(state: string): string {
  return PAYMENT_LABELS.get(state) ?? state;
}

export function originLabel(origin: string): string {
  return ORIGIN_LABELS.get(origin) ?? origin;
}

export function lineLabel(status: string): string {
  return LINE_LABELS.get(status) ?? status;
}

export function cardStatusLabel(status: string): string {
  return CARD_STATUS_LABELS.get(status) ?? status;
}

export function entryLabel(status: string): string {
  return ENTRY_LABELS.get(status) ?? status;
}
