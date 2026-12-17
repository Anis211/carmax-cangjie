import { promptAction } from '@kit.ArkUI';
import { api } from '../../core/ApiClient';
import { errorText, submissionKey } from '../../core/AdminApi';
import { ChatComponent, ChatHistory, ChatMessage, ChatReply } from '../../core/RepairModels';
import { formatDateTime } from '../../core/Format';
import { BODY_SIZE, CAPTION_SIZE, GAP, PAGE_PADDING, PANEL_RADIUS } from '../../core/Theme';
import { caption, errorLine } from '../../components/AdminKit';
import { AppButton } from '../../components/AppButton';
import { Card } from '../../components/Card';
import { toneText } from '../../components/StatusPill';

type Props = Record<string, Object>;

function str(props: Props, key: string): string {
  const value = props[key];
  return typeof value === 'string' ? value : typeof value === 'number' ? `${value}` : '';
}

function num(props: Props, key: string): number {
  const value = props[key];
  return typeof value === 'number' ? value : 0;
}

function obj(props: Props, key: string): Props {
  const value = props[key];
  return value !== null && value !== undefined && typeof value === 'object' && !Array.isArray(value) ? value as Props : {};
}

function list(props: Props, key: string): Props[] {
  const value = props[key];
  return Array.isArray(value) ? value as Props[] : [];
}

const TITLES: Map<string, string> = new Map<string, string>([
  ['booking_detail', 'Запись'], ['bookings_orders_workspace', 'Записи и заказы'], ['arrival_candidates', 'Прибытие'],
  ['walk_in_summary', 'Клиент без записи'], ['parts_draft', 'Список запчастей'], ['work_log', 'Новая работа'],
  ['repair_work_manager', 'Работы визита'], ['repair_work_change_confirm', 'Изменение работы'],
  ['payment_change_confirm', 'Оплата'], ['part_price_change_confirm', 'Цена запчасти'],
  ['end_session_confirm', 'Завершение визита']
]);

interface QuestionBody {
  question: string;
}

interface LogBody {
  action: string;
  serviceType: string;
  description: string;
  changedProposalItemIds: number[];
  shopStockParts: Object[];
  cost: string;
  assignedWorkerId: number;
  submissionKey: string;
}

interface PaymentBody {
  submissionKey: string;
  targets: Record<string, Object>[];
  attachOrders: boolean;
  paymentMethod: string | null;
}

interface StartBody {
  action: string;
  reservationId: number;
  assignedWorkerId: number | null;
  boxNumber: number | null;
}

@Component
struct AssistantCard {
  @Consume('nav') nav: NavPathStack;
  component: ChatComponent = { key: '', props: {} };
  @State done: string = '';
  @State busy: boolean = false;
  @State error: string = '';

  async act(work: () => Promise<string>): Promise<void> {
    this.busy = true;
    try {
      this.done = await work();
      this.error = '';
    } catch (e) {
      this.error = errorText(e);
    } finally {
      this.busy = false;
    }
  }

  openSession(id: number): void {
    if (id > 0) {
      this.nav.pushPath({ name: 'RepairSession', param: id });
    }
  }

  post(path: string, body: Props): Promise<Object> {
    return api<Object>('POST', path, body);
  }

  startBooking(reservationId: number, props: Props): void {
    this.act(async () => {
      const body: StartBody = {
        action: 'start_booking', reservationId: reservationId,
        assignedWorkerId: num(props, 'assignedWorkerId') > 0 ? num(props, 'assignedWorkerId') : null,
        boxNumber: num(props, 'boxNumber') > 0 ? num(props, 'boxNumber') : null
      };
      const started = await api<Props>('POST', '/api/admin/sessions', body as Object as Props);
      this.openSession(num(started, 'sessionId'));
      return 'Визит начат';
    });
  }

  logWork(props: Props): void {
    const prefill = obj(props, 'prefill');
    const ids = list(props, 'parts').filter((part: Props) => part['selected'] === true).map((part: Props) => num(part, 'id'));
    this.act(async () => {
      const body: LogBody = {
        action: 'log', serviceType: str(prefill, 'workName'), description: str(prefill, 'description'),
        changedProposalItemIds: ids, shopStockParts: [], cost: str(prefill, 'cost'),
        assignedWorkerId: num(props, 'assignedWorkerId'), submissionKey: str(props, 'submissionKey')
      };
      await this.post(`/api/admin/sessions/${num(props, 'sessionId')}/work`, body as Object as Props);
      return 'Работа записана';
    });
  }

  changeWork(props: Props, operation: string): void {
    const work = obj(props, 'work');
    this.act(async () => {
      const body: Props = { 'submissionKey': str(props, 'submissionKey'), 'operation': operation, 'workId': str(work, 'workId') };
      if (operation === 'update') {
        body['patch'] = obj(props, 'patch');
      }
      await this.post(`/api/admin/sessions/${num(props, 'sessionId')}/repair-works`, body);
      return operation === 'delete' ? 'Работа удалена' : 'Работа изменена';
    });
  }

  pay(props: Props, targets: Props[]): void {
    const method = str(props, 'proposedPaymentMethod');
    this.act(async () => {
      const refs: Props[] = targets.map((target: Props): Props => {
        const ref: Props = { 'kind': str(target, 'kind'), 'recordId': str(target, 'recordId'), 'parentId': num(target, 'parentId') };
        return ref;
      });
      const body: PaymentBody = {
        submissionKey: str(props, 'submissionKey'), targets: refs, attachOrders: true, paymentMethod: method === '' ? null : method
      };
      await this.post(`/api/admin/sessions/${num(props, 'sessionId')}/payments`, body as Object as Props);
      return method === '' ? 'Оплата снята' : 'Оплата отмечена';
    });
  }

  setPrice(props: Props, target: Props): void {
    this.act(async () => {
      const ref: Props = { 'recordId': num(target, 'recordId'), 'parentId': num(target, 'parentId') };
      const body: Props = { 'submissionKey': str(props, 'submissionKey'), 'price': str(props, 'proposedPrice'), 'targets': [ref],
        'attachOrders': target['attachable'] === true };
      await this.post(`/api/admin/sessions/${num(props, 'sessionId')}/part-prices`, body);
      return 'Цена обновлена';
    });
  }

  endSession(props: Props): void {
    this.act(async () => {
      const body: Props = { 'action': 'end', 'submissionKey': str(props, 'submissionKey') };
      await this.post(`/api/admin/sessions/${num(props, 'sessionId')}/end`, body);
      return 'Визит завершён, клиент уведомлён';
    });
  }

  @Builder
  sessions(props: Props) {
    caption('Для какого визита?')
    ForEach(list(props, 'sessions'), (session: Props) => {
      Text(`${str(session, 'licensePlate')} · ${str(session, 'clientName')} · ${str(session, 'carLabel')} ›`)
        .fontSize(CAPTION_SIZE).fontColor($r('app.color.accent_text')).onClick(() => this.openSession(num(session, 'sessionId')))
    }, (session: Props) => str(session, 'sessionId'))
  }

  @Builder
  action(label: string, run: () => void) {
    if (this.done === '') {
      AppButton({ label: label, loading: this.busy, action: run })
    }
  }

  @Builder
  body(key: string, props: Props) {
    if (key === 'booking_detail') {
      caption(`${str(props, 'reservationCode')} · ${formatDateTime(str(props, 'appointmentAt'))}`)
      caption(`${str(obj(props, 'client'), 'name')} · ${str(obj(props, 'car'), 'make')} ${str(obj(props, 'car'), 'model')}`)
      Text('Открыть запись ›').fontSize(CAPTION_SIZE).fontColor($r('app.color.accent_text'))
        .onClick(() => this.nav.pushPath({ name: 'BookingDetail', param: num(props, 'id') }))
    } else if (key === 'bookings_orders_workspace') {
      caption(`Записей в работе: ${list(obj(props, 'bookings'), 'active').length} · заказов: ${list(props, 'partOrders').length} · ` +
        `визитов: ${list(props, 'activeSessions').length}`)
      ForEach(list(obj(props, 'bookings'), 'active'), (booking: Props) => {
        caption(`• ${formatDateTime(str(booking, 'appointmentAt'))} · ${str(obj(booking, 'client'), 'name')}`)
      }, (booking: Props) => str(booking, 'id'))
    } else if (key === 'arrival_candidates') {
      if (str(props, 'outcome') === 'started') {
        Text('Визит уже открыт ›').fontSize(CAPTION_SIZE).fontColor($r('app.color.accent_text'))
          .onClick(() => this.openSession(num(props, 'sessionId')))
      } else if (str(props, 'outcome') === 'confirm_required') {
        caption(`${str(props, 'plate')} · ${str(props, 'clientName')} · ${str(props, 'carLabel')}`)
        caption(`Бокс: ${num(props, 'boxNumber') > 0 ? num(props, 'boxNumber') : 'не указан'}`)
        this.action('Начать визит', () => this.startBooking(num(props, 'reservationId'), props))
      } else {
        caption(list(props, 'candidates').length === 0 ? 'Запись не найдена — откройте визит без записи во вкладке «Визиты»' :
          'Выберите запись')
        ForEach(list(props, 'candidates'), (candidate: Props) => {
          Text(`${str(candidate, 'plate')} · ${str(candidate, 'clientName')} · начать ›`).fontSize(CAPTION_SIZE)
            .fontColor($r('app.color.accent_text')).onClick(() => this.startBooking(num(candidate, 'reservationId'), props))
        }, (candidate: Props) => str(candidate, 'reservationId'))
      }
    } else if (key === 'walk_in_summary') {
      caption(`Госномер: ${str(obj(props, 'prefill'), 'plate')} · ${str(obj(props, 'prefill'), 'make')} ` +
        `${str(obj(props, 'prefill'), 'model')}`)
      caption('Заполните имя и телефон клиента во вкладке «Визиты» → «Без записи»')
    } else if (key === 'parts_draft') {
      if (str(props, 'outcome') === 'session_required') {
        this.sessions(props)
      } else {
        ForEach(list(props, 'items'), (item: Props) => {
          caption(`• ${str(item, 'name')}${item['quantityUnspecified'] === true ? '' : ` × ${num(item, 'quantity')}`}`)
        }, (item: Props) => str(item, 'localId'))
        Text('Открыть визит ›').fontSize(CAPTION_SIZE).fontColor($r('app.color.accent_text'))
          .onClick(() => this.openSession(num(props, 'sessionId')))
      }
    } else if (key === 'work_log') {
      caption(`${str(obj(props, 'prefill'), 'workName')} · ${str(obj(props, 'prefill'), 'cost')} ₸`)
      if (str(obj(props, 'prefill'), 'cost') !== '' && num(props, 'assignedWorkerId') > 0 &&
        str(obj(props, 'prefill'), 'workName') !== '') {
        this.action('Записать работу', () => this.logWork(props))
      } else {
        Text('Не хватает данных — дополните в визите ›').fontSize(CAPTION_SIZE).fontColor($r('app.color.accent_text'))
          .onClick(() => this.openSession(num(props, 'sessionId')))
      }
    } else if (key === 'repair_work_manager') {
      Text('Открыть работы визита ›').fontSize(CAPTION_SIZE).fontColor($r('app.color.accent_text'))
        .onClick(() => this.openSession(num(props, 'sessionId')))
    } else if (key === 'repair_work_change_confirm') {
      if (str(props, 'outcome') === 'session_required') {
        this.sessions(props)
      } else if (str(props, 'outcome') === 'confirm_required') {
        caption(`${str(obj(props, 'work'), 'name')}: ${JSON.stringify(obj(props, 'patch'))}`)
        this.action('Применить', () => this.changeWork(props, 'update'))
      } else if (str(props, 'outcome') === 'delete_confirm_required') {
        caption(`Удалить «${str(obj(props, 'work'), 'name')}»?`)
        this.action('Удалить работу', () => this.changeWork(props, 'delete'))
      } else if (str(props, 'outcome') === 'delete_refused') {
        Text('Работу нельзя удалить: к ней привязаны детали или клиент уже уведомлён').fontSize(CAPTION_SIZE)
          .fontColor(toneText('warning'))
      } else {
        caption('Уточните, какую работу изменить:')
        ForEach(list(props, 'works'), (work: Props) => {
          caption(`• ${str(work, 'name')} · ${str(work, 'cost')} ₸`)
        }, (work: Props) => str(work, 'workId'))
      }
    } else if (key === 'payment_change_confirm') {
      caption(`Способ: ${str(props, 'proposedPaymentMethod') === '' ? 'не указан' : str(props, 'proposedPaymentMethod')}`)
      if (str(props, 'outcome') === 'confirm_required') {
        caption(str(obj(props, 'target'), 'name'))
        this.action('Отметить оплату', () => this.pay(props, [obj(props, 'target')]))
      } else if (str(props, 'outcome') === 'bulk_confirm_required') {
        caption(`Позиций: ${list(props, 'targets').length}`)
        this.action('Отметить все', () => this.pay(props, list(props, 'targets')))
      } else {
        ForEach(list(props, 'targets'), (target: Props) => {
          Text(`${str(target, 'name')} ›`).fontSize(CAPTION_SIZE).fontColor($r('app.color.accent_text'))
            .onClick(() => this.pay(props, [target]))
        }, (target: Props) => `${str(target, 'kind')}:${str(target, 'recordId')}`)
      }
    } else if (key === 'part_price_change_confirm') {
      if (str(props, 'outcome') === 'session_required') {
        this.sessions(props)
      } else {
        caption(`Цена: ${str(props, 'proposedPrice') === '' ? 'не указана' : `${str(props, 'proposedPrice')} ₸`}`)
        if (str(props, 'outcome') === 'confirm_required' && str(props, 'proposedPrice') !== '') {
          caption(str(obj(props, 'target'), 'name'))
          this.action('Установить цену', () => this.setPrice(props, obj(props, 'target')))
        } else if (str(props, 'proposedPrice') !== '') {
          ForEach(list(props, 'targets').filter((target: Props) => target['locked'] !== true), (target: Props) => {
            Text(`${str(target, 'name')} · ${str(target, 'orderLabel')} ›`).fontSize(CAPTION_SIZE)
              .fontColor($r('app.color.accent_text')).onClick(() => this.setPrice(props, target))
          }, (target: Props) => str(target, 'recordId'))
        }
      }
    } else if (key === 'end_session_confirm') {
      caption(`${str(props, 'clientName')} · ${str(props, 'carLabel')} ${str(props, 'plate')}`)
      caption(`К оплате: ${str(obj(props, 'payment'), 'outstanding')} ₸`)
      this.action('Завершить визит', () => this.endSession(props))
    }
  }

  build() {
    Column({ space: 6 }) {
      Text(TITLES.get(this.component.key) ?? this.component.key).fontSize(BODY_SIZE).fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.copy'))
      this.body(this.component.key, this.component.props)
      if (this.done !== '') {
        Text(this.done).fontSize(CAPTION_SIZE).fontColor(toneText('success'))
      }
      errorLine(this.error)
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
  }
}

@Component
export struct AssistantPanel {
  @State messages: ChatMessage[] = [];
  @State question: string = '';
  @State busy: boolean = false;
  @State error: string = '';
  private scroller: Scroller = new Scroller();

  aboutToAppear(): void {
    this.load();
  }

  async load(): Promise<void> {
    try {
      this.messages = (await api<ChatHistory>('GET', '/api/chat/admin-question')).messages;
      this.error = '';
      setTimeout(() => { this.scroller.scrollEdge(Edge.Bottom); }, 0);
    } catch (e) {
      this.error = errorText(e);
    }
  }

  async ask(): Promise<void> {
    const text = this.question.trim();
    if (text === '') {
      return;
    }
    this.busy = true;
    const mine: ChatMessage = { role: 'user', text: text, component: null };
    this.messages = this.messages.concat([mine]);
    this.question = '';
    try {
      const body: QuestionBody = { question: text };
      const reply = await api<ChatReply>('POST', '/api/chat/admin-question', body as Object as Record<string, Object>);
      this.messages = this.messages.concat([reply.message]);
      this.error = '';
    } catch (e) {
      this.error = errorText(e);
      promptAction.showToast({ message: this.error });
    } finally {
      this.busy = false;
      setTimeout(() => { this.scroller.scrollEdge(Edge.Bottom); }, 0);
    }
  }

  build() {
    Column({ space: GAP }) {
      Scroll(this.scroller) {
        Column({ space: GAP }) {
          if (this.messages.length === 0) {
            caption('Напишите, что произошло: «Камри 123ABC02 приехала, бокс 2», «колодки оплатили каспи», «снять кордан 50000»')
          }
          ForEach(this.messages, (message: ChatMessage, index: number) => {
            if (message.role === 'user') {
              Text(message.text ?? '').fontSize(BODY_SIZE).fontColor($r('app.color.on_accent'))
                .backgroundColor($r('app.color.accent')).borderRadius(PANEL_RADIUS).padding(GAP)
                .alignSelf(ItemAlign.End)
            } else if (message.component !== null) {
              Card() {
                AssistantCard({ component: message.component as ChatComponent })
              }
            } else {
              Text(message.text ?? '').fontSize(BODY_SIZE).fontColor($r('app.color.copy'))
                .backgroundColor($r('app.color.panel')).borderRadius(PANEL_RADIUS).padding(GAP)
            }
          }, (message: ChatMessage, index: number) => `${message.id ?? `local-${index}`}`)
        }
        .alignItems(HorizontalAlign.Start)
        .padding(PAGE_PADDING)
        .width('100%')
      }
      .align(Alignment.Top)
      .layoutWeight(1)
      errorLine(this.error)
      Row({ space: GAP }) {
        TextInput({ placeholder: 'Сообщение ассистенту', text: this.question }).layoutWeight(1)
          .onChange((value: string) => {
            this.question = value;
          })
          .onSubmit(() => this.ask())
        AppButton({ label: 'Отправить', loading: this.busy, ready: this.question.trim() !== '', action: () => this.ask() })
          .width(110)
      }
      .padding({ left: PAGE_PADDING, right: PAGE_PADDING, bottom: PAGE_PADDING })
    }
    .height('100%')
  }
}
