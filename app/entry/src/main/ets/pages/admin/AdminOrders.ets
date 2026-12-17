import { t } from '../../core/I18n';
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
  { id: 'all', label: t('Все') }, { id: 'pending', label: t('Запрос') }, { id: 'ordered', label: t('Заказано') },
  { id: 'in_transit', label: t('В пути') }, { id: 'partial', label: t('Частично') }, { id: 'received', label: t('Получено') },
  { id: 'overdue', label: t('Просрочено') }, { id: 'blocking', label: t('Блокирует ремонт') }
];
const ARCHIVE_CHIPS: ChipOption[] = [
  { id: 'active', label: t('Активные') }, { id: 'history', label: t('История') }, { id: 'all', label: t('Все заказы') }
];
const LINE_STATUSES: ChipOption[] = [
  { id: 'pending', label: t('Запрос') }, { id: 'ordered', label: t('Заказано') }, { id: 'shipped', label: t('В пути') },
  { id: 'received', label: t('Получено') }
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
            Text(t('Заказ №{0}', group.ref)).fontSize(BODY_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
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
          Text(t('Просрочена поставка')).fontSize(CAPTION_SIZE).fontColor(toneText('danger'))
        }
        if (group.flags.blocking) {
          Text(t('Блокирует ремонт')).fontSize(CAPTION_SIZE).fontColor(toneText('danger'))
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
            AppButton({ label: t('Новая закупка для клиента'), action: () => this.nav.pushPath({ name: 'AdminPurchase' }) })
            SearchField({ placeholder: t('Номер заказа, клиент, деталь, артикул или VIN'), onSearch: (text: string) => {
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
                metric(`${this.page.summary.groups}`, t('заказов · строк {0}', this.page.summary.lines))
                metric(formatMoney(this.page.summary.value), t('сумма · себестоимость {0}', formatMoney(this.page.summary.cost)))
              }
              .width('100%')
              if (this.page.groups.length === 0) {
                caption(t('Заказов с такими условиями нет.'))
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
    .title(t('Заказы'))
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
      body as Object as Record<string, Object>), t('Статус: {0}', lineLabel(status)));
  }

  fulfil(action: string, itemIds: number[]): void {
    const body: Fulfilment = { submissionKey: submissionKey(), action: action };
    if (itemIds.length > 0) {
      body.itemIds = itemIds;
    }
    this.run(() => api<Object>('POST', `/api/admin/workspace/orders/${this.orderId}/fulfilment`,
      body as Object as Record<string, Object>), action === 'handover' ? t('Отмечено: выдано клиенту') : t('Отмечено: установлено'));
  }

  @Builder
  lineCard(line: ProcurementLine, attached: boolean) {
    Card() {
      Text(line.part.name).fontSize(BODY_SIZE).fontWeight(FontWeight.Medium).fontColor($r('app.color.copy'))
      caption(`${line.part.brand} · ${line.part.article} · ${line.quantity} × ${formatMoney(line.unitPrice)}`)
      caption(`${vendorLabel(line.supplier)}${line.warehouse !== null ? ` · ${line.warehouse}` : ''}` +
        `${line.unitCost !== null ? t(' · себестоимость {0}', formatMoney(line.unitCost * line.quantity)) : ''}`)
      Row({ space: 8 }) {
        StatusPill({ status: line.status, label: lineLabel(line.status) })
        if (line.eta !== null) {
          caption(t('срок {0}', formatDateTime(line.eta)))
        }
      }
      if (line.handedOverAt !== null) {
        caption(t('Выдано клиенту {0}', formatDateTime(line.handedOverAt)))
      } else {
        Text(t('Выдать эту позицию ›')).fontSize(CAPTION_SIZE).fontColor($r('app.color.accent_text'))
          .onClick(() => this.fulfil('handover', [line.id]))
      }
      if (attached && line.status === 'received') {
        Text(t('Отметить установленной ›')).fontSize(CAPTION_SIZE).fontColor($r('app.color.accent_text'))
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
                caption(t('В счёте ремонта #{0}', this.group.repair.id))
              }
              if (this.group.balance !== null) {
                caption(t('Оплачено {0} · остаток {1}', formatMoney(this.group.balance.paid), formatMoney(this.group.balance.outstanding)))
              }
              Text(t('Карточка клиента ›')).fontSize(CAPTION_SIZE).fontColor($r('app.color.accent_text'))
                .onClick(() => this.nav.pushPath({ name: 'AdminCustomer', param: this.group?.customer.id ?? 0 }))
              Text(t('Подбор запчастей для заказа ›')).fontSize(CAPTION_SIZE).fontColor($r('app.color.accent_text'))
                .onClick(() => this.nav.pushPath({ name: 'OrderSelection', param: this.orderId }))
            }
            sectionTitle(t('Статус поставки для всех позиций'))
            ChipRow({ options: LINE_STATUSES, selected: '', onSelect: (id: string) => this.setStatus(id) })
            if (this.group.handover !== 'all') {
              AppButton({ label: t('Выдать весь заказ клиенту'), loading: this.busy, action: () => this.fulfil('handover', []) })
            }
            sectionTitle(t('Позиции'))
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
    .title(this.group !== null ? t('Заказ №{0}', this.group.ref) : t('Заказ'))
    .backgroundColor($r('app.color.ground'))
  }
}
