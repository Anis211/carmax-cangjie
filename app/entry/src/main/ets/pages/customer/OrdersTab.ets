import { PartOrder } from '../../core/Models';
import { formatDate, formatMoney } from '../../core/Format';
import { BODY_SIZE, CAPTION_SIZE, GAP, HEADING_SIZE, KICKER_SIZE, TITLE_SIZE } from '../../core/Theme';
import { AppButton } from '../../components/AppButton';
import { Card } from '../../components/Card';
import { DiscountLine } from '../../components/DiscountLine';
import { EmptyState } from '../../components/EmptyState';
import { StatusPill } from '../../components/StatusPill';

@Component
export struct OrdersTab {
  @Consume('nav') nav: NavPathStack;
  @Prop orders: PartOrder[] = [];

  @Builder
  orderCard(order: PartOrder) {
    Column() {
      Card() {
        Row() {
          Column({ space: 2 }) {
            Text('Номер заказа').fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
            Text(`№${order.order_id}`).fontSize(BODY_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
          StatusPill({ status: order.active ? 'in-progress' : 'completed' })
        }
        .width('100%')
        Text(`${formatDate(order.purchase_date)} · позиций: ${order.items.length} · ${formatMoney(order.total)}`)
          .fontSize(CAPTION_SIZE).fontColor($r('app.color.copy_soft'))
        if (order.reference_total !== null) {
          DiscountLine({ listTotal: order.reference_total,
            label: `Скидка за ремонт в нашем сервисе (${order.discount_percent}%)`, saved: order.discount_saved })
        }
        Text('Подробнее ›').fontSize(CAPTION_SIZE).fontColor($r('app.color.accent_text'))
      }
    }
    .onClick(() => this.nav.pushPath({ name: 'OrderDetails', param: order }))
  }

  build() {
    Column({ space: GAP }) {
      Text('Покупка запчастей').fontSize(KICKER_SIZE).fontColor($r('app.color.accent_text'))
      Text('Заказы').fontSize(TITLE_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
      Text('Следите за каждой запчастью от подтверждения до доставки.')
        .fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
      AppButton({ label: 'Найти запчасти', secondary: true, action: () => this.nav.pushPath({ name: 'Catalog' }) })
      if (this.orders.length === 0) {
        EmptyState({ title: 'Заказов запчастей пока нет',
          text: 'Когда вы закажете запчасть через Carmax, здесь появится статус её доставки.' })
      }
      ForEach(this.orders.filter((order: PartOrder) => order.active), (order: PartOrder) => {
        this.orderCard(order)
      }, (order: PartOrder) => `${order.id}`)
      if (this.orders.some((order: PartOrder) => !order.active)) {
        Text('История заказов').fontSize(HEADING_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
        ForEach(this.orders.filter((order: PartOrder) => !order.active), (order: PartOrder) => {
          this.orderCard(order)
        }, (order: PartOrder) => `${order.id}`)
      }
    }
    .alignItems(HorizontalAlign.Start)
  }
}
