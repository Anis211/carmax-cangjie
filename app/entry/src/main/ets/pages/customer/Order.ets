import { promptAction } from '@kit.ArkUI';
import { api, ApiError } from '../../core/ApiClient';
import { CartLine, MAX_QUANTITY, PlacedOrder } from '../../core/Models';
import { formatMoney } from '../../core/Format';
import { BODY_SIZE, CAPTION_SIZE, GAP, HEADING_SIZE, PAGE_PADDING } from '../../core/Theme';
import { AppButton } from '../../components/AppButton';
import { Card } from '../../components/Card';
import { EmptyState } from '../../components/EmptyState';

interface OrderLine {
  quote_id: string;
  quantity: number;
}

interface OrderResult {
  order: PlacedOrder;
}

@Component
export struct Order {
  @Consume('nav') nav: NavPathStack;
  @StorageLink('cart') cart: CartLine[] = [];
  @StorageProp('token') token: string = '';
  @State placing: boolean = false;

  total(): number {
    return this.cart.reduce((sum: number, line: CartLine) => sum + line.offer.price * line.quantity, 0);
  }

  setQuantity(line: CartLine, quantity: number): void {
    this.cart = quantity <= 0 ? this.cart.filter((other: CartLine) => other.offer.quote_id !== line.offer.quote_id) :
      this.cart.map((other: CartLine): CartLine => other.offer.quote_id === line.offer.quote_id ?
        { offer: other.offer, quantity: quantity } : other);
  }

  async place(): Promise<void> {
    if (this.token === '') {
      promptAction.showToast({ message: 'Войдите, чтобы оформить заказ' });
      this.nav.pushPath({ name: 'SignIn' });
      return;
    }
    this.placing = true;
    try {
      const lines = this.cart.map((line: CartLine): OrderLine => ({ quote_id: line.offer.quote_id, quantity: line.quantity }));
      const result = await api<OrderResult>('POST', '/api/account/part-orders', { 'items': lines });
      this.cart = [];
      promptAction.showToast({ message: `Заказ №${result.order.order_id} на ${formatMoney(result.order.total)} оформлен. ` +
        'Статус — в разделе «Заказы».' });
      this.nav.pop();
    } catch (e) {
      promptAction.showToast({ message: (e as ApiError).message });
    } finally {
      this.placing = false;
    }
  }

  build() {
    NavDestination() {
      Scroll() {
        Column({ space: GAP }) {
          if (this.cart.length === 0) {
            EmptyState({ title: 'Корзина пуста', text: 'Добавьте запчасти из каталога.', actionLabel: 'Открыть каталог',
              action: () => this.nav.replacePath({ name: 'Catalog' }) })
          }
          ForEach(this.cart, (line: CartLine) => {
            Card() {
              Text(line.offer.name).fontSize(BODY_SIZE).fontWeight(FontWeight.Medium).fontColor($r('app.color.copy'))
              Text(`${line.offer.brand} ${line.offer.article} · ${formatMoney(line.offer.price)} за шт.`).fontSize(CAPTION_SIZE)
                .fontColor($r('app.color.muted'))
              Row() {
                Counter() {
                  Text(`${line.quantity}`).fontSize(BODY_SIZE).fontColor($r('app.color.copy'))
                }
                .enableInc(line.quantity < MAX_QUANTITY)
                .onInc(() => this.setQuantity(line, line.quantity + 1))
                .onDec(() => this.setQuantity(line, line.quantity - 1))
                Blank()
                Text(formatMoney(line.offer.price * line.quantity)).fontSize(BODY_SIZE).fontColor($r('app.color.copy'))
              }
              .width('100%')
            }
          }, (line: CartLine) => `${line.offer.quote_id}:${line.quantity}`)
          if (this.cart.length > 0) {
            Card() {
              Row() {
                Text('Итого').fontSize(HEADING_SIZE).fontColor($r('app.color.copy')).layoutWeight(1)
                Text(formatMoney(this.total())).fontSize(HEADING_SIZE).fontWeight(FontWeight.Bold)
                  .fontColor($r('app.color.copy'))
              }
              .width('100%')
              Text('Цены зафиксированы на 2 часа с момента поиска; скидка по карте уже учтена.')
                .fontSize(CAPTION_SIZE).fontColor($r('app.color.accent_text'))
              Text('Самовывоз из сервиса Carmax. Оплата при получении, мы сообщим, когда запчасти поступят.')
                .fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
              AppButton({ label: this.placing ? 'Оформляем…' : 'Оформить заказ', loading: this.placing,
                action: () => this.place() })
            }
          }
        }
        .padding(PAGE_PADDING)
      }
      .align(Alignment.Top)
      .height('100%')
    }
    .title('Корзина')
    .backgroundColor($r('app.color.ground'))
  }
}
