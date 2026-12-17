import { t } from '../../core/I18n';
import { api, ApiError } from '../../core/ApiClient';
import { OrderItem, PartOrder } from '../../core/Models';
import { formatDate, formatMoney } from '../../core/Format';
import { BODY_SIZE, CAPTION_SIZE, GAP, HEADING_SIZE, PAGE_PADDING } from '../../core/Theme';
import { Card } from '../../components/Card';
import { fact } from '../../components/Fact';
import { StatusPill } from '../../components/StatusPill';

interface ItemResult {
  item: OrderItem;
}

@Component
export struct OrderDetails {
  @Prop order: PartOrder;
  @State detail: OrderItem | null = null;
  @State detailError: string = '';
  @State showDetail: boolean = false;

  async open(item: OrderItem): Promise<void> {
    this.detail = item;
    this.detailError = '';
    this.showDetail = true;
    try {
      this.detail = (await api<ItemResult>('GET', `/api/account/part-orders/${this.order.id}/items/${item.id}`)).item;
    } catch (e) {
      this.detailError = (e as ApiError).message;
    }
  }

  @Builder
  detailSheet() {
    Column({ space: GAP }) {
      if (this.detail !== null) {
        Text(this.detail.name).fontSize(HEADING_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
        StatusPill({ status: this.detail.status })
        fact(t('Бренд'), this.detail.brand)
        fact(t('Артикул'), this.detail.article)
        fact(t('Количество'), t('{0} шт.', this.detail.quantity))
        fact(t('Цена'), formatMoney(this.detail.price))
        fact(t('Сумма'), formatMoney(this.detail.price * this.detail.quantity))
        fact(t('Поступление'), this.detail.arrival_date !== null ? formatDate(this.detail.arrival_date) :
          (this.detail.delivery_label ?? t('Срок уточняется')))
        fact(t('Оплата'), this.detail.paid ? t('Оплачено') : t('Не оплачено'))
      }
      if (this.detailError !== '') {
        Text(this.detailError).fontSize(CAPTION_SIZE).fontColor($r('app.color.danger_text'))
      }
    }
    .alignItems(HorizontalAlign.Start)
    .padding(PAGE_PADDING)
  }

  build() {
    NavDestination() {
      Scroll() {
        Column({ space: GAP }) {
          Card() {
            Text(`${formatDate(this.order.purchase_date)} · ${formatMoney(this.order.total)}`)
              .fontSize(BODY_SIZE).fontColor($r('app.color.copy'))
            StatusPill({ status: this.order.active ? 'in-progress' : 'completed' })
          }
          ForEach(this.order.items, (item: OrderItem) => {
            Column() {
              Card() {
                Row({ space: GAP }) {
                  Column({ space: 2 }) {
                    Text(item.name).fontSize(BODY_SIZE).fontWeight(FontWeight.Medium).fontColor($r('app.color.copy'))
                    Text(`${item.brand} · ${item.quantity} × ${formatMoney(item.price)}`).fontSize(CAPTION_SIZE)
                      .fontColor($r('app.color.muted'))
                  }
                  .alignItems(HorizontalAlign.Start)
                  .layoutWeight(1)
                  StatusPill({ status: item.status })
                }
                .width('100%')
              }
            }
            .onClick(() => this.open(item))
          }, (item: OrderItem) => `${item.id}`)
        }
        .padding(PAGE_PADDING)
      }
      .align(Alignment.Top)
      .height('100%')
      .bindSheet($$this.showDetail, this.detailSheet(), { detents: [SheetSize.MEDIUM] })
    }
    .title(t('Заказ №{0}', this.order.order_id))
    .backgroundColor($r('app.color.ground'))
  }
}
