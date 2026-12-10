import { promptAction } from '@kit.ArkUI';
import { api } from '../../core/ApiClient';
import { errorText, submissionKey, withQuery } from '../../core/AdminApi';
import { CustomerDetail, CustomerDetailResult, CustomerOrder, CustomerPage, CustomerRow, CustomerVehicle, CustomerVisit,
  HistoryEvent, UnpaidDocument } from '../../core/AdminModels';
import { formatDate, formatDateTime, formatMoney } from '../../core/Format';
import { BODY_SIZE, CAPTION_SIZE, CONTROL_HEIGHT, CONTROL_RADIUS, GAP, HEADING_SIZE, PAGE_PADDING } from '../../core/Theme';
import { caption, ChipOption, ChipRow, errorLine, metric, SearchField, sectionTitle } from '../../components/AdminKit';
import { AppButton } from '../../components/AppButton';
import { Card } from '../../components/Card';
import { StatusPill, toneText } from '../../components/StatusPill';

const DEBT_CHIPS: ChipOption[] = [{ id: 'all', label: 'Все' }, { id: 'with', label: 'С долгом' }, { id: 'without', label: 'Без долга' }];
const KIND_CHIPS: ChipOption[] = [
  { id: 'all', label: 'Все клиенты' }, { id: 'orders', label: 'С заказами' }, { id: 'repairs', label: 'С ремонтами' }
];
const METHOD_CHIPS: ChipOption[] = [{ id: 'cash', label: 'Наличные' }, { id: 'bank', label: 'Банк' }];

@Component
export struct AdminBalances {
  @Consume('nav') nav: NavPathStack;
  @State page: CustomerPage | null = null;
  @State debt: string = 'with';
  @State kind: string = 'all';
  @State query: string = '';
  @State error: string = '';
  @State loading: boolean = false;

  aboutToAppear(): void {
    this.load();
  }

  async load(): Promise<void> {
    this.loading = true;
    try {
      this.page = await api<CustomerPage>('GET', withQuery('/api/admin/workspace/customers',
        [['debt', this.debt], ['kind', this.kind], ['q', this.query]]));
      this.error = '';
    } catch (e) {
      this.error = errorText(e);
    } finally {
      this.loading = false;
    }
  }

  build() {
    NavDestination() {
      Refresh({ refreshing: $$this.loading }) {
        Scroll() {
          Column({ space: GAP }) {
            SearchField({ placeholder: 'Имя, телефон или VIN', onSearch: (text: string) => {
              this.query = text;
              this.load();
            } })
            ChipRow({ options: DEBT_CHIPS, selected: this.debt, onSelect: (id: string) => {
              this.debt = id;
              this.load();
            } })
            ChipRow({ options: KIND_CHIPS, selected: this.kind, onSelect: (id: string) => {
              this.kind = id;
              this.load();
            } })
            errorLine(this.error)
            if (this.page !== null && this.page.counts !== null) {
              Row({ space: GAP }) {
                metric(`${this.page.counts.with}`, 'с долгом')
                metric(`${this.page.counts.without}`, 'без долга')
              }
              .width('100%')
            }
            ForEach(this.page?.customers ?? [], (customer: CustomerRow) => {
              Column() {
                Card() {
                  Row({ space: GAP }) {
                    Column({ space: 2 }) {
                      Text(customer.name).fontSize(BODY_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
                      caption(`${customer.phone ?? 'без телефона'} · заказов ${customer.orders} · ремонтов ${customer.repairs}`)
                    }
                    .alignItems(HorizontalAlign.Start)
                    .layoutWeight(1)
                    Text(formatMoney(customer.balance.outstanding)).fontSize(BODY_SIZE)
                      .fontColor(customer.balance.outstanding > 0 ? toneText('danger') : $r('app.color.copy'))
                  }
                  .width('100%')
                  if (customer.unpaidCount > 0) {
                    caption(`Неоплаченных документов: ${customer.unpaidCount} · самый старый ${formatDate(customer.oldestUnpaidAt)}`)
                  }
                }
              }
              .onClick(() => this.nav.pushPath({ name: 'AdminCustomer', param: customer.id }))
            }, (customer: CustomerRow) => `${customer.id}:${customer.balance.outstanding}`)
          }
          .alignItems(HorizontalAlign.Start)
          .padding(PAGE_PADDING)
        }
        .align(Alignment.Top)
        .height('100%')
      }
      .onRefreshing(() => this.load())
    }
    .title('Баланс')
    .backgroundColor($r('app.color.ground'))
  }
}

interface LedgerBody {
  submissionKey: string;
  amount: string;
  method: string;
  comment: string;
  document?: string;
}

interface NotesPatch {
  notes: string;
}

interface ContactBody {
  submissionKey: string;
  patch: NotesPatch;
}

@Component
export struct AdminCustomer {
  @Consume('nav') nav: NavPathStack;
  @Prop customerId: number = 0;
  @State detail: CustomerDetail | null = null;
  @State error: string = '';
  @State paying: boolean = false;
  @State amount: string = '';
  @State method: string = 'cash';
  @State comment: string = '';
  @State document: string = '';
  @State busy: boolean = false;
  @State notes: string = '';
  @State tab: string = 'documents';
  paymentKey: string = submissionKey();

  aboutToAppear(): void {
    this.load();
  }

  async load(): Promise<void> {
    try {
      this.detail = (await api<CustomerDetailResult>('GET', `/api/admin/workspace/customers/${this.customerId}`)).customer;
      this.notes = this.detail.notes ?? '';
      this.error = '';
    } catch (e) {
      this.error = errorText(e);
    }
  }

  openPayment(document: UnpaidDocument | null): void {
    this.document = document?.key ?? '';
    this.amount = document !== null ? `${document.outstanding}` : `${this.detail?.balance.outstanding ?? 0}`;
    this.paymentKey = submissionKey();
    this.paying = true;
  }

  async pay(): Promise<void> {
    this.busy = true;
    try {
      const body: LedgerBody = { submissionKey: this.paymentKey, amount: this.amount, method: this.method, comment: this.comment };
      if (this.document !== '') {
        body.document = this.document;
      }
      await api<Object>('POST', `/api/admin/workspace/customers/${this.customerId}/payments`,
        body as Object as Record<string, Object>);
      this.paying = false;
      promptAction.showToast({ message: 'Оплата принята' });
      await this.load();
    } catch (e) {
      this.error = errorText(e);
    } finally {
      this.busy = false;
    }
  }

  async saveNotes(): Promise<void> {
    try {
      const body: ContactBody = { submissionKey: submissionKey(), patch: { notes: this.notes } };
      await api<Object>('PATCH', `/api/admin/workspace/crm/${this.customerId}`, body as Object as Record<string, Object>);
      promptAction.showToast({ message: 'Комментарий сохранён' });
    } catch (e) {
      this.error = errorText(e);
    }
  }

  @Builder
  paymentSheet() {
    Column({ space: GAP }) {
      Text('Принять оплату').fontSize(HEADING_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
      caption(this.document === '' ? 'Сумма распределится на самые старые долги' :
        (this.detail?.unpaid.find((doc: UnpaidDocument) => doc.key === this.document)?.ref ?? ''))
      TextInput({ text: this.amount, placeholder: 'Сумма, ₸' })
        .type(InputType.NUMBER_DECIMAL)
        .height(CONTROL_HEIGHT)
        .borderRadius(CONTROL_RADIUS)
        .onChange((value: string) => {
          this.amount = value;
        })
      ChipRow({ options: METHOD_CHIPS, selected: this.method, onSelect: (id: string) => {
        this.method = id;
      } })
      TextInput({ text: this.comment, placeholder: 'Комментарий' })
        .height(CONTROL_HEIGHT)
        .borderRadius(CONTROL_RADIUS)
        .maxLength(500)
        .onChange((value: string) => {
          this.comment = value;
        })
      errorLine(this.error)
      AppButton({ label: 'Записать оплату', loading: this.busy, action: () => this.pay() })
    }
    .alignItems(HorizontalAlign.Start)
    .padding(PAGE_PADDING)
  }

  @Builder
  orderCard(order: CustomerOrder) {
    Card() {
      Row() {
        Text(`Заказ №${order.ref}`).fontSize(BODY_SIZE).fontWeight(FontWeight.Medium).fontColor($r('app.color.copy')).layoutWeight(1)
        Text(formatMoney(order.balance.total)).fontSize(BODY_SIZE).fontColor($r('app.color.copy'))
      }
      .width('100%')
      caption(`${formatDate(order.at)} · позиций ${order.lines.length}${order.countedIn === 'visit' ? ` · в счёте ремонта #${order.reservationId}` : ''}`)
      if (order.countedIn === 'order') {
        caption(`Оплачено ${formatMoney(order.balance.paid)} · остаток ${formatMoney(order.balance.outstanding)}`)
      }
      Text('Открыть заказ ›').fontSize(CAPTION_SIZE).fontColor($r('app.color.accent_text'))
        .onClick(() => this.nav.pushPath({ name: 'AdminOrder', param: order.id }))
    }
  }

  @Builder
  visitCard(visit: CustomerVisit) {
    Card() {
      Row() {
        Text(`Ремонт ${visit.ref}`).fontSize(BODY_SIZE).fontWeight(FontWeight.Medium).fontColor($r('app.color.copy')).layoutWeight(1)
        StatusPill({ status: visit.status })
      }
      .width('100%')
      caption(`${formatDate(visit.at)} · ${visit.vehicle.label ?? ''} ${visit.vehicle.plate ?? ''}`)
      caption(`Итого ${formatMoney(visit.balance.total)} · оплачено ${formatMoney(visit.balance.paid)} · остаток ${formatMoney(visit.balance.outstanding)}`)
      if (!visit.balance.complete) {
        caption(`Цены уточняются: ${visit.balance.pendingLines}`)
      }
    }
  }

  build() {
    NavDestination() {
      Scroll() {
        Column({ space: GAP }) {
          errorLine(this.error)
          if (this.detail !== null) {
            Card() {
              Text(this.detail.name).fontSize(HEADING_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
              caption([this.detail.phone ?? '', this.detail.email ?? ''].filter((part: string) => part !== '').join(' · '))
              caption(`Клиент с ${formatDate(this.detail.since)}${this.detail.manual ? ' · добавлен вручную' : ''}`)
              Row({ space: GAP }) {
                metric(formatMoney(this.detail.balance.outstanding), 'долг')
                metric(formatMoney(this.detail.balance.paid), 'оплачено')
              }
              .width('100%')
              if (this.detail.balance.outstanding > 0) {
                AppButton({ label: 'Принять оплату', action: () => this.openPayment(null) })
              }
            }
            ChipRow({ options: [{ id: 'documents', label: 'Документы' }, { id: 'history', label: 'История' },
              { id: 'profile', label: 'Карточка' }], selected: this.tab, onSelect: (id: string) => {
              this.tab = id;
            } })
            if (this.tab === 'documents') {
              if (this.detail.unpaid.length > 0) {
                sectionTitle('Не оплачено')
                ForEach(this.detail.unpaid, (doc: UnpaidDocument) => {
                  Row({ space: GAP }) {
                    Column({ space: 2 }) {
                      Text(doc.ref).fontSize(BODY_SIZE).fontColor($r('app.color.copy'))
                      caption(`${formatDate(doc.at)} · остаток ${formatMoney(doc.outstanding)}`)
                    }
                    .alignItems(HorizontalAlign.Start)
                    .layoutWeight(1)
                    Text('Оплатить').fontSize(CAPTION_SIZE).fontColor($r('app.color.accent_text')).onClick(() => this.openPayment(doc))
                  }
                  .width('100%')
                }, (doc: UnpaidDocument) => doc.key)
              }
              sectionTitle('Заказы')
              ForEach(this.detail.orders, (order: CustomerOrder) => {
                this.orderCard(order)
              }, (order: CustomerOrder) => `${order.id}`)
              sectionTitle('Ремонты')
              ForEach(this.detail.visits, (visit: CustomerVisit) => {
                this.visitCard(visit)
              }, (visit: CustomerVisit) => `${visit.id}`)
            } else if (this.tab === 'history') {
              ForEach(this.detail.history, (event: HistoryEvent) => {
                Card() {
                  Row() {
                    Text(event.title).fontSize(BODY_SIZE).fontColor(event.tone === 'success' ? toneText('success') : $r('app.color.copy'))
                      .layoutWeight(1)
                    if (event.amount !== null) {
                      Text(formatMoney(event.amount)).fontSize(CAPTION_SIZE).fontColor($r('app.color.copy'))
                    }
                  }
                  .width('100%')
                  caption(`${formatDateTime(event.at)}${event.detail !== '' ? ` · ${event.detail}` : ''}`)
                }
              }, (event: HistoryEvent) => event.id)
            } else {
              sectionTitle('Автомобили')
              ForEach(this.detail.vehicles, (vehicle: CustomerVehicle) => {
                caption(`${vehicle.label ?? 'Автомобиль'} · ${vehicle.vin}${vehicle.plate !== null ? ` · ${vehicle.plate}` : ''}`)
              }, (vehicle: CustomerVehicle) => vehicle.vin)
              AppButton({ label: 'Добавить автомобиль', secondary: true,
                action: () => this.nav.pushPath({ name: 'AdminAddVehicle', param: this.customerId }) })
              sectionTitle('Комментарий администратора')
              TextArea({ text: this.notes, placeholder: 'Заметки о клиенте' })
                .height(120)
                .borderRadius(CONTROL_RADIUS)
                .onChange((value: string) => {
                  this.notes = value;
                })
              AppButton({ label: 'Сохранить комментарий', secondary: true, action: () => this.saveNotes() })
            }
          }
        }
        .alignItems(HorizontalAlign.Start)
        .padding(PAGE_PADDING)
      }
      .align(Alignment.Top)
      .height('100%')
      .bindSheet($$this.paying, this.paymentSheet(), { detents: [SheetSize.MEDIUM, SheetSize.LARGE] })
    }
    .title('Клиент')
    .backgroundColor($r('app.color.ground'))
  }
}
