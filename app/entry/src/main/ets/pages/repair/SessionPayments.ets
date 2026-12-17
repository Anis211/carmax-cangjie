import { t } from '../../core/I18n';
import { promptAction } from '@kit.ArkUI';
import { api } from '../../core/ApiClient';
import { errorText, submissionKey } from '../../core/AdminApi';
import { OrderFamily, OrderItem, OrderPage, SessionPage, VisitWork } from '../../core/RepairModels';
import { formatDateTime, formatMoney } from '../../core/Format';
import { BODY_SIZE, CAPTION_SIZE, GAP } from '../../core/Theme';
import { caption, ChipOption, ChipRow, errorLine, sectionTitle } from '../../components/AdminKit';
import { Card } from '../../components/Card';

const METHODS: ChipOption[] = [{ id: 'kaspi', label: 'Kaspi' }, { id: 'cash', label: t('Наличные') }, { id: 'none', label: t('Не оплачено') }];

interface TargetRef {
  kind: string;
  recordId: string;
  parentId: number;
}

interface PaymentBody {
  submissionKey: string;
  targets: TargetRef[];
  paymentMethod: string | null;
}

interface PriceTarget {
  recordId: number;
  parentId: number;
}

interface PriceBody {
  submissionKey: string;
  price: string;
  targets: PriceTarget[];
}

interface OrderRef {
  partOrderId: number;
}

@Component
export struct SessionPayments {
  sessionId: number = 0;
  @Prop page: SessionPage;
  reload: () => void = () => {
  };
  @State unattached: OrderFamily[] = [];
  @State pricing: number = 0;
  @State price: string = '';
  @State error: string = '';

  aboutToAppear(): void {
    this.loadOrders();
  }

  async loadOrders(): Promise<void> {
    if (this.page.session.status !== 'active') {
      return;
    }
    try {
      this.unattached = (await api<OrderPage>('GET', `/api/admin/sessions/${this.sessionId}/part-orders`)).orders;
    } catch (e) {
      this.unattached = [];
    }
  }

  async run(work: () => Promise<void>): Promise<void> {
    try {
      await work();
      this.error = '';
      this.reload();
    } catch (e) {
      this.error = errorText(e);
    }
  }

  pay(target: TargetRef, method: string): void {
    this.run(async () => {
      const body: PaymentBody = { submissionKey: submissionKey(), targets: [target], paymentMethod: method === 'none' ? null : method };
      await api<Object>('POST', `/api/admin/sessions/${this.sessionId}/payments`, body as Object as Record<string, Object>);
      promptAction.showToast({ message: t('Оплата отмечена') });
    });
  }

  reprice(item: OrderItem, order: OrderFamily): void {
    this.run(async () => {
      const target: PriceTarget = { recordId: item.sourceItemId, parentId: order.recordId };
      const body: PriceBody = { submissionKey: submissionKey(), price: this.price.trim(), targets: [target] };
      await api<Object>('POST', `/api/admin/sessions/${this.sessionId}/part-prices`, body as Object as Record<string, Object>);
      this.pricing = 0;
    });
  }

  move(order: OrderFamily, method: string): void {
    this.run(async () => {
      const body: OrderRef = { partOrderId: order.recordId };
      await api<Object>(method, `/api/admin/sessions/${this.sessionId}/part-orders`, body as Object as Record<string, Object>);
      await this.loadOrders();
    });
  }

  workTarget(work: VisitWork): TargetRef {
    const target: TargetRef = { kind: 'repair_work', recordId: `${work.recordId}`, parentId: this.page.session.reservationId ?? 0 };
    return target;
  }

  itemTarget(item: OrderItem, order: OrderFamily): TargetRef {
    const target: TargetRef = { kind: 'part', recordId: `${item.sourceItemId}`, parentId: order.recordId };
    return target;
  }

  @Builder
  methodRow(current: string | null, target: TargetRef) {
    ChipRow({ options: METHODS, selected: current ?? 'none', onSelect: (id: string) => this.pay(target, id) })
  }

  build() {
    Column({ space: GAP }) {
      errorLine(this.error)
      sectionTitle(t('Работы'))
      ForEach(this.page.session.currentWork, (work: VisitWork) => {
        Card() {
          Row() {
            Text(work.name).fontSize(BODY_SIZE).fontColor($r('app.color.copy')).layoutWeight(1)
            Text(formatMoney(work.cost)).fontSize(BODY_SIZE).fontColor($r('app.color.copy'))
          }
          .width('100%')
          this.methodRow(work.paymentMethod, this.workTarget(work))
        }
      }, (work: VisitWork) => `${work.recordId}:${work.paymentMethod ?? ''}`)
      sectionTitle(t('Запчасти визита'))
      ForEach(this.page.session.purchasedParts.filter((order: OrderFamily) => order.reservationId === this.page.session.reservationId),
        (order: OrderFamily) => {
          Card() {
            Row() {
              Text(t('Заказ {0}', order.sourceId)).fontSize(BODY_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
                .layoutWeight(1)
              if (this.page.session.status === 'active') {
                Text(t('Отвязать')).fontSize(CAPTION_SIZE).fontColor($r('app.color.danger_text')).onClick(() => this.move(order, 'DELETE'))
              }
            }
            .width('100%')
            ForEach(order.items, (item: OrderItem) => {
              Column({ space: 4 }) {
                Row() {
                  Text(`${item.name} × ${item.quantity}`).fontSize(CAPTION_SIZE).fontColor($r('app.color.copy')).layoutWeight(1)
                  Text(formatMoney(item.price * item.quantity)).fontSize(CAPTION_SIZE).fontColor($r('app.color.copy'))
                    .onClick(() => {
                      this.pricing = item.sourceItemId;
                      this.price = `${item.price}`;
                    })
                }
                .width('100%')
                if (this.pricing === item.sourceItemId) {
                  Row({ space: GAP }) {
                    TextInput({ placeholder: t('Цена за штуку'), text: this.price }).type(InputType.Number).layoutWeight(1)
                      .onChange((value: string) => {
                        this.price = value;
                      })
                    Text(t('Сохранить')).fontSize(CAPTION_SIZE).fontColor($r('app.color.accent_text'))
                      .onClick(() => this.reprice(item, order))
                  }
                }
                this.methodRow(item.paid ? item.paymentMethod : null, this.itemTarget(item, order))
              }
              .alignItems(HorizontalAlign.Start)
            }, (item: OrderItem) => `${item.sourceItemId}:${item.price}:${item.paymentMethod ?? ''}`)
          }
        }, (order: OrderFamily) => order.id)
      if (this.unattached.length > 0) {
        sectionTitle(t('Заказы клиента за сегодня'))
        ForEach(this.unattached, (order: OrderFamily) => {
          Card() {
            Text(t('Заказ {0} · {1}', order.sourceId, formatMoney(order.total))).fontSize(BODY_SIZE).fontColor($r('app.color.copy'))
            caption(formatDateTime(order.orderDate))
            Text(t('Привязать к визиту')).fontSize(CAPTION_SIZE).fontColor($r('app.color.accent_text')).onClick(() => this.move(order, 'POST'))
          }
        }, (order: OrderFamily) => order.id)
      }
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
  }
}
