const money = new Intl.NumberFormat('ru-RU', { maximumFractionDigits: 0 });
const day = new Intl.DateTimeFormat('ru-RU', { day: '2-digit', month: 'short', year: 'numeric' });
const dayTime = new Intl.DateTimeFormat('ru-RU', { day: '2-digit', month: 'short', hour: '2-digit', minute: '2-digit' });

const STATUS_LABELS: Map<string, string> = new Map<string, string>([
  ['active', 'Активен'], ['ended', 'Завершён'], ['scheduled', 'Запланировано'], ['appointed', 'Назначено'],
  ['pending', 'Ожидает'], ['estimated', 'Предварительно'], ['final', 'Итоговая цена'], ['in-progress', 'В работе'],
  ['ordered', 'Заказано'], ['shipped', 'В доставке'], ['received', 'Получено'], ['installed', 'Установлено'],
  ['delivered', 'Доставлено'], ['completed', 'Завершено'], ['cancelled', 'Отменено']
]);
const SUCCESS = ['completed', 'delivered', 'received', 'installed', 'ended', 'fresh', 'steady'];
const INFO = ['in-progress', 'ordered', 'shipped', 'active'];

export function formatMoney(value: number): string {
  return `${money.format(Math.round(value))} ₸`;
}

export function formatDate(value: string | null): string {
  return value ? day.format(new Date(value)) : 'Дата не указана';
}

export function formatDateTime(value: string | null): string {
  return value ? dayTime.format(new Date(value)) : '';
}

export function statusLabel(status: string): string {
  return STATUS_LABELS.get(status) ?? status.replace(/[-_]/g, ' ');
}

export function statusTone(status: string): string {
  if (SUCCESS.includes(status)) {
    return 'success';
  }
  if (INFO.includes(status)) {
    return 'info';
  }
  return status === 'cancelled' || status === 'overdue' ? 'danger' : 'warning';
}

export function carTitle(make: string | null, model: string | null, fallback: string): string {
  const title = [make ?? '', model ?? ''].join(' ').trim();
  return title === '' ? fallback : title;
}

export function pluralRu(count: number, one: string, few: string, many: string): string {
  const tens = count % 100;
  const units = count % 10;
  if (tens >= 11 && tens <= 14) {
    return many;
  }
  return units === 1 ? one : units >= 2 && units <= 4 ? few : many;
}
