import { t } from '../../core/I18n';
import { api } from '../../core/ApiClient';
import { errorText, submissionKey } from '../../core/AdminApi';
import { EndConfirmation, EndResult, SessionEvent, SessionPage, WarningBucket } from '../../core/RepairModels';
import { formatDateTime, formatMoney } from '../../core/Format';
import { BODY_SIZE, CAPTION_SIZE, GAP, PAGE_PADDING } from '../../core/Theme';
import { caption, ChipOption, ChipRow, errorLine, metric } from '../../components/AdminKit';
import { AppButton } from '../../components/AppButton';
import { Card } from '../../components/Card';
import { toneText } from '../../components/StatusPill';
import { plateLine } from './SessionsPanel';
import { SessionWorks } from './SessionWorks';
import { SessionParts } from './SessionParts';
import { SessionPayments } from './SessionPayments';

const TABS: ChipOption[] = [
  { id: 'feed', label: t('Лента') }, { id: 'works', label: t('Работы') }, { id: 'parts', label: t('Запчасти') },
  { id: 'payments', label: t('Оплата') }, { id: 'end', label: t('Завершить') }
];

const EVENT_LABELS: Map<string, string> = new Map<string, string>([
  ['session_started', t('Визит начат')], ['worker_assigned', t('Назначен мастер')], ['box_assigned', t('Бокс назначен')],
  ['repair_work_logged', t('Работа записана')], ['repair_work_notified', t('Клиент уведомлён о работе')],
  ['repair_work_cost_corrected', t('Стоимость работы исправлена')], ['admin_note', t('Заметка администратора')],
  ['session_ended', t('Визит завершён')], ['pickup_notification_sent', t('Клиент уведомлён о выдаче')],
  ['part_order_attached', t('Заказ привязан к визиту')], ['part_order_detached', t('Заказ отвязан от визита')],
  ['shop_parts_needed', t('Нужны детали со склада')], ['worker_report', t('Отчёт мастера')],
  ['part_marked_reusable', t('Старая деталь подходит')], ['part_manual_sourcing_noted', t('Деталь ищем вручную')]
]);

function eventText(event: SessionEvent): string {
  const payload = event.payload;
  const parts: string[] = [];
  for (const key of ['text', 'serviceType', 'workerName', 'title', 'stage', 'partName']) {
    const value = payload[key];
    if (typeof value === 'string' && value !== '') {
      parts.push(value);
    }
  }
  if (typeof payload['cost'] === 'string') {
    parts.push(`${payload['cost']} ₸`);
  }
  if (typeof payload['boxNumber'] === 'number') {
    parts.push(t('бокс {0}', payload['boxNumber']));
  }
  return parts.join(' · ');
}

function warningLine(title: string, bucket: WarningBucket): string {
  return bucket.count === 0 ? '' : `${title}: ${bucket.count}${bucket.names.length > 0 ? ` (${bucket.names.join(', ')})` : ''}`;
}

interface AckBody {
  throughEventId: number;
}

interface NoteBody {
  action: string;
  sessionId: number;
  text: string;
}

@Component
export struct RepairSession {
  sessionId: number = 0;
  @State page: SessionPage | null = null;
  @State tab: string = 'feed';
  @State note: string = '';
  @State confirm: EndConfirmation | null = null;
  @State pickup: string = '';
  @State busy: boolean = false;
  @State error: string = '';

  aboutToAppear(): void {
    this.load();
  }

  async load(): Promise<void> {
    try {
      this.page = await api<SessionPage>('GET', `/api/admin/sessions/${this.sessionId}`);
      this.error = '';
      this.acknowledge();
    } catch (e) {
      this.error = errorText(e);
    }
  }

  async acknowledge(): Promise<void> {
    const events = (this.page?.events ?? []).filter((event: SessionEvent) => event.direction === 'client');
    if (events.length === 0 || (this.page?.session.unreadCount ?? 0) === 0) {
      return;
    }
    const body: AckBody = { throughEventId: events[events.length - 1].id };
    try {
      await api<Object>('POST', `/api/admin/sessions/${this.sessionId}/acknowledge`, body as Object as Record<string, Object>);
    } catch (e) {
    }
  }

  async run(work: () => Promise<void>): Promise<void> {
    this.busy = true;
    try {
      await work();
      this.error = '';
    } catch (e) {
      this.error = errorText(e);
    } finally {
      this.busy = false;
    }
  }

  addNote(): void {
    this.run(async () => {
      const body: NoteBody = { action: 'add_admin_note', sessionId: this.sessionId, text: this.note.trim() };
      await api<Object>('POST', '/api/admin/sessions', body as Object as Record<string, Object>);
      this.note = '';
      await this.load();
    });
  }

  prepareEnd(): void {
    this.run(async () => {
      this.confirm = await api<EndConfirmation>('GET', `/api/admin/sessions/${this.sessionId}/end`);
    });
  }

  finish(action: string): void {
    this.run(async () => {
      const body: Record<string, Object> = action === 'end' ?
        { 'action': 'end', 'submissionKey': this.confirm?.submissionKey ?? submissionKey() } : { 'action': action };
      const result = await api<EndResult>('POST', `/api/admin/sessions/${this.sessionId}/end`, body);
      this.pickup = result.pickup.status;
      this.confirm = null;
      await this.load();
    });
  }

  @Builder
  feed(page: SessionPage) {
    Row({ space: GAP }) {
      TextInput({ placeholder: t('Заметка для команды'), text: this.note }).layoutWeight(1).onChange((value: string) => {
        this.note = value;
      })
      Text(t('Добавить')).fontSize(CAPTION_SIZE).fontColor($r('app.color.accent_text'))
        .enabled(this.note.trim() !== '').onClick(() => this.addNote())
    }
    .width('100%')
    ForEach(page.events.slice().reverse(), (event: SessionEvent) => {
      Column({ space: 2 }) {
        Row({ space: GAP }) {
          Text(EVENT_LABELS.get(event.type) ?? (event.direction === 'client' ? t('Сообщение клиента') : event.type))
            .fontSize(CAPTION_SIZE).fontColor(event.direction === 'client' ? toneText('info') : $r('app.color.muted'))
          Blank()
          Text(formatDateTime(event.createdAt)).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
        }
        .width('100%')
        if (eventText(event) !== '') {
          Text(eventText(event)).fontSize(BODY_SIZE).fontColor($r('app.color.copy'))
        }
      }
      .alignItems(HorizontalAlign.Start)
      .width('100%')
    }, (event: SessionEvent) => `${event.id}`)
  }

  @Builder
  ending(page: SessionPage) {
    if (page.session.status !== 'active') {
      caption(t('Визит завершён {0}', formatDateTime(page.session.endedAt)))
      caption(page.session.pickup.status === 'notified' ? t('Клиент уведомлён о выдаче') : t('Уведомление о выдаче не отправлено'))
      if (page.session.pickup.status !== 'notified') {
        AppButton({ label: t('Отправить уведомление ещё раз'), secondary: true, loading: this.busy,
          action: () => this.finish('retry_notification') })
      }
    } else if (this.confirm === null) {
      AppButton({ label: t('Подготовить завершение'), loading: this.busy, action: () => this.prepareEnd() })
    } else {
      Card() {
        Text(`${this.confirm.clientName} · ${this.confirm.carLabel} ${this.confirm.plate}`).fontSize(BODY_SIZE)
          .fontColor($r('app.color.copy'))
        if (this.confirm.payment !== null) {
          caption(t('К оплате: {0} из {1}', formatMoney(this.confirm.payment.outstanding), formatMoney(this.confirm.payment.total)))
        }
        ForEach([warningLine(t('Ждём ответа клиента'), this.confirm.warnings.pendingClientReply),
          warningLine(t('Ждут решения'), this.confirm.warnings.pendingAdminDecisions),
          warningLine(t('Клиент выбирает аналог'), this.confirm.warnings.pendingAnalogChoices)]
          .filter((line: string) => line !== ''), (line: string) => {
          Text(line).fontSize(CAPTION_SIZE).fontColor(toneText('warning'))
        }, (line: string) => line)
        AppButton({ label: t('Завершить визит и уведомить клиента'), loading: this.busy, action: () => this.finish('end') })
      }
    }
    if (this.pickup !== '') {
      caption(this.pickup === 'notified' ? t('Уведомление о выдаче отправлено') : t('Уведомление не доставлено — повторите'))
    }
  }

  build() {
    NavDestination() {
      Scroll() {
        Column({ space: GAP }) {
          if (this.page !== null) {
            Text(plateLine(this.page.session)).fontSize(BODY_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
            caption(`${this.page.session.client.name ?? t('Клиент')}${this.page.session.client.phone !== null ?
              ` · ${this.page.session.client.phone}` : ''}`)
            Row({ space: GAP }) {
              metric(this.page.session.payment !== null ? formatMoney(this.page.session.payment.total) : '—', t('Итого'))
              metric(this.page.session.payment !== null ? formatMoney(this.page.session.payment.outstanding) : '—', t('К оплате'))
              metric(this.page.session.boxNumber !== null ? `${this.page.session.boxNumber}` : '—', t('Бокс'))
            }
            ChipRow({ options: TABS, selected: this.tab, onSelect: (id: string) => {
              this.tab = id;
            } })
            errorLine(this.error)
            if (this.tab === 'feed') {
              this.feed(this.page)
            } else if (this.tab === 'works') {
              SessionWorks({ sessionId: this.sessionId, page: this.page, reload: () => this.load() })
            } else if (this.tab === 'parts') {
              SessionParts({ sessionId: this.sessionId, page: this.page, reload: () => this.load() })
            } else if (this.tab === 'payments') {
              SessionPayments({ sessionId: this.sessionId, page: this.page, reload: () => this.load() })
            } else {
              this.ending(this.page)
            }
          } else {
            errorLine(this.error)
            LoadingProgress().width(40).height(40)
          }
        }
        .alignItems(HorizontalAlign.Start)
        .padding(PAGE_PADDING)
        .width('100%')
      }
      .align(Alignment.Top)
      .height('100%')
    }
    .title(t('Визит'))
    .backgroundColor($r('app.color.ground'))
  }
}
