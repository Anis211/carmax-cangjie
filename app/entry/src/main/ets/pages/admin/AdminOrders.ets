import { promptAction } from '@kit.ArkUI';
import { api } from '../../core/ApiClient';
import { errorText, lineLabel, orderStateLabel, originLabel, paymentLabel, submissionKey, vendorLabel,
  withQuery } from '../../core/AdminApi';
import { OrderGroup, OrderGroupResult, OrderPage, ProcurementLine } from '../../core/AdminModels';
import { formatDate, formatDateTime, formatMoney } from '../../core/Format';
import { BODY_SIZE, CAPTION_SIZE, GAP, PAGE_PADDING } from '../../core/Theme';
import { caption, ChipOption, ChipRow, errorLine, metric, SearchField, sectionTitle } from '../../components/AdminKit';
import { AppButton } from '../../components/AppButton';
import { Card } from '../../components/Card';
import { StatusPill, toneText } from '../../components/StatusPill';

const STATE_CHIPS: ChipOption[] = [
  { id: 'all', label: 'Все' }, { id: 'pending', label: 'Запрос' }, { id: 'ordered', label: 'Заказано' },
  { id: 'in_transit', label: 'В пути' }, { id: 'partial', label: 'Частично' }, { id: 'received', label: 'Получено' },
  { id: 'overdue', label: 'Просрочено' }, { id: 'blocking', label: 'Блокирует ремонт' }
];
const ARCHIVE_CHIPS: ChipOption[] = [
  { id: 'active', label: 'Активные' }, { id: 'history', label: 'История' }, { id: 'all', label: 'Все заказы' }
];
const LINE_STATUSES: ChipOption[] = [
  { id: 'pending', label: 'Запрос' }, { id: 'ordered', label: 'Заказано' }, { id: 'shipped', label: 'В пути' },
  { id: 'received', label: 'Получено' }
];

@Component
export struct AdminOrders {
  @Consume('nav') nav: NavPathStack;
  @State page: OrderPage | null = null;
  @State state: string = 'all';
  @State archive: string = 'active';
  @State query: string = '';
  @State error: string = '';
  @State loading: boolean = false;

  aboutToAppear(): void {
    this.load();
  }

  async load(): Promise<void> {
    this.loading = true;
    try {
      this.page = await api<OrderPage>('GET', withQuery('/api/admin/workspace/orders',
        [['state', this.state], ['archive', this.archive], ['q', this.query]]));
      this.error = '';
    } catch (e) {
      this.error = errorText(e);
    } finally {
      this.loading = false;
    }
  }

  @Builder
  groupCard(group: OrderGroup) {
    Column() {
      Card() {
        Row({ space: GAP }) {
          Column({ space: 2 }) {
            Text(`Заказ №${group.ref}`).fontSize(BODY_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
            caption(`${formatDate(group.createdAt)} · ${originLabel(group.origin)}`)
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
          Text(formatMoney(group.totals.total)).fontSize(BODY_SIZE).fontColor($r('app.color.copy'))
        }
        .width('100%')
        caption(`${group.customer.name}${group.customer.phone !== null ? ` · ${group.customer.phone}` : ''}`)
        Row({ space: 8 }) {
          StatusPill({ status: group.state === 'received' ? 'received' : 'ordered', label: orderStateLabel(group.state) })
          StatusPill({ status: group.payment === 'paid' ? 'completed' : 'pending', label: paymentLabel(group.payment) })
        }
        if (group.breakdown !== '') {
          caption(group.breakdown)
        }
        if (group.flags.overdue) {
          Text('Просрочена поставка').fontSize(CAPTION_SIZE).fontColor(toneText('danger'))
        }
        if (group.flags.blocking) {
          Text('Блокирует ремонт').fontSize(CAPTION_SIZE).fontColor(toneText('danger'))
        }
      }
    }
    .onClick(() => this.nav.pushPath({ name: 'AdminOrder', param: group.id }))
  }

  build() {
    NavDestination() {
      Refresh({ refreshing: $$this.loading }) {
        Scroll() {
          Column({ space: GAP }) {
            AppButton({ label: 'Новая закупка для клиента', action: () => this.nav.pushPath({ name: 'AdminPurchase' }) })
            SearchField({ placeholder: 'Номер заказа, клиент, деталь, артикул или VIN', onSearch: (text: string) => {
              this.query = text;
              this.load();
            } })
            ChipRow({ options: ARCHIVE_CHIPS, selected: this.archive, onSelect: (id: string) => {
              this.archive = id;
              this.load();
            } })
            ChipRow({ options: STATE_CHIPS, selected: this.state, onSelect: (id: string) => {
              this.state = id;
              this.load();
            } })
            errorLine(this.error)
            if (this.page !== null) {
              Row({ space: GAP }) {
                metric(`${this.page.summary.groups}`, `заказов · строк ${this.page.summary.lines}`)
                metric(formatMoney(this.page.summary.value), `сумма · себестоимость ${formatMoney(this.page.summary.cost)}`)
              }
              .width('100%')
              if (this.page.groups.length === 0) {
                caption('Заказов с такими условиями нет.')
              }
              ForEach(this.page.groups, (group: OrderGroup) => {
                this.groupCard(group)
              }, (group: OrderGroup) => `${group.id}`)
            }
          }
          .alignItems(HorizontalAlign.Start)
          .padding(PAGE_PADDING)
        }
        .align(Alignment.Top)
        .height('100%')
      }
      .onRefreshing(() => this.load())
    }
    .title('Заказы')
    .backgroundColor($r('app.color.ground'))
  }
}

interface StatePatch {
  status: string;
}

interface Fulfilment {
  submissionKey: string;
  action: string;
  itemIds?: number[];
}

@Component
export struct AdminOrder {
  @Consume('nav') nav: NavPathStack;
  @Prop orderId: number = 0;
  @State group: OrderGroup | null = null;
  @State error: string = '';
  @State busy: boolean = false;

  aboutToAppear(): void {
    this.load();
  }

  async load(): Promise<void> {
    try {
      this.group = (await api<OrderGroupResult>('GET', `/api/admin/workspace/orders/${this.orderId}`)).group;
      this.error = '';
    } catch (e) {
      this.error = errorText(e);
    }
  }

  async run(work: () => Promise<Object>, done: string): Promise<void> {
    this.busy = true;
    try {
      await work();
      promptAction.showToast({ message: done });
      await this.load();
    } catch (e) {
      this.error = errorText(e);
    } finally {
      this.busy = false;
    }
  }

  setStatus(status: string): void {
    const body: StatePatch = { status: status };
    this.run(() => api<Object>('PATCH', `/api/admin/part-orders/${encodeURIComponent(`part_order:${this.orderId}`)}`,
      body as Object as Record<string, Object>), `Статус: ${lineLabel(status)}`);
  }

  fulfil(action: string, itemIds: number[]): void {
    const body: Fulfilment = { submissionKey: submissionKey(), action: action };
    if (itemIds.length > 0) {
      body.itemIds = itemIds;
    }
    this.run(() => api<Object>('POST', `/api/admin/workspace/orders/${this.orderId}/fulfilment`,
      body as Object as Record<string, Object>), action === 'handover' ? 'Отмечено: выдано клиенту' : 'Отмечено: установлено');
  }

  @Builder
  lineCard(line: ProcurementLine, attached: boolean) {
    Card() {
      Text(line.part.name).fontSize(BODY_SIZE).fontWeight(FontWeight.Medium).fontColor($r('app.color.copy'))
      caption(`${line.part.brand} · ${line.part.article} · ${line.quantity} × ${formatMoney(line.unitPrice)}`)
      caption(`${vendorLabel(line.supplier)}${line.warehouse !== null ? ` · ${line.warehouse}` : ''}` +
        `${line.unitCost !== null ? ` · себестоимость ${formatMoney(line.unitCost * line.quantity)}` : ''}`)
      Row({ space: 8 }) {
        StatusPill({ status: line.status, label: lineLabel(line.status) })
        if (line.eta !== null) {
          caption(`срок ${formatDateTime(line.eta)}`)
        }
      }
      if (line.handedOverAt !== null) {
        caption(`Выдано клиенту ${formatDateTime(line.handedOverAt)}`)
      } else {
        Text('Выдать эту позицию ›').fontSize(CAPTION_SIZE).fontColor($r('app.color.accent_text'))
          .onClick(() => this.fulfil('handover', [line.id]))
      }
      if (attached && line.status === 'received') {
        Text('Отметить установленной ›').fontSize(CAPTION_SIZE).fontColor($r('app.color.accent_text'))
          .onClick(() => this.fulfil('install', [line.id]))
      }
    }
  }

  build() {
    NavDestination() {
      Scroll() {
        Column({ space: GAP }) {
          errorLine(this.error)
          if (this.group !== null) {
            Card() {
              Text(`${this.group.customer.name}`).fontSize(BODY_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
              caption(`${formatDate(this.group.createdAt)} · ${originLabel(this.group.origin)} · ${formatMoney(this.group.totals.total)}`)
              caption(`${orderStateLabel(this.group.state)} · ${paymentLabel(this.group.payment)}`)
              if (this.group.repair !== null) {
                caption(`В счёте ремонта #${this.group.repair.id}`)
              }
              if (this.group.balance !== null) {
                caption(`Оплачено ${formatMoney(this.group.balance.paid)} · остаток ${formatMoney(this.group.balance.outstanding)}`)
              }
              Text('Карточка клиента ›').fontSize(CAPTION_SIZE).fontColor($r('app.color.accent_text'))
                .onClick(() => this.nav.pushPath({ name: 'AdminCustomer', param: this.group?.customer.id ?? 0 }))
              Text('Подбор запчастей для заказа ›').fontSize(CAPTION_SIZE).fontColor($r('app.color.accent_text'))
                .onClick(() => this.nav.pushPath({ name: 'OrderSelection', param: this.orderId }))
            }
            sectionTitle('Статус поставки для всех позиций')
            ChipRow({ options: LINE_STATUSES, selected: '', onSelect: (id: string) => this.setStatus(id) })
            if (this.group.handover !== 'all') {
              AppButton({ label: 'Выдать весь заказ клиенту', loading: this.busy, action: () => this.fulfil('handover', []) })
            }
            sectionTitle('Позиции')
            ForEach(this.group.lines, (line: ProcurementLine) => {
              this.lineCard(line, this.group?.repair !== null)
            }, (line: ProcurementLine) => `${line.id}:${line.status}:${line.handedOverAt ?? ''}`)
          }
        }
        .alignItems(HorizontalAlign.Start)
        .padding(PAGE_PADDING)
      }
      .align(Alignment.Top)
      .height('100%')
    }
    .title(this.group !== null ? `Заказ №${this.group.ref}` : 'Заказ')
    .backgroundColor($r('app.color.ground'))
  }
}
