import { promptAction } from '@kit.ArkUI';
import { CartLine, MAX_QUANTITY, CatalogPart } from '../../core/Models';
import { formatMoney } from '../../core/Format';
import { BODY_SIZE, CAPTION_SIZE, GAP, KICKER_SIZE, PAGE_PADDING, TITLE_SIZE } from '../../core/Theme';
import { AppButton } from '../../components/AppButton';
import { Card } from '../../components/Card';

@Component
export struct PartPage {
  @Consume('nav') nav: NavPathStack;
  @Prop part: CatalogPart;
  @StorageLink('cart') cart: CartLine[] = [];
  @State quantity: number = 1;

  addToCart(): void {
    const existing = this.cart.find((line: CartLine) => line.part.id === this.part.id);
    const others = this.cart.filter((line: CartLine) => line.part.id !== this.part.id);
    const quantity = Math.min(MAX_QUANTITY, (existing?.quantity ?? 0) + this.quantity);
    this.cart = others.concat([{ part: this.part, quantity: quantity }]);
    promptAction.showToast({ message: `В корзине: ${this.part.name} × ${quantity}` });
  }

  build() {
    NavDestination() {
      Scroll() {
        Column({ space: GAP }) {
          Card() {
            Text(`${this.part.category} · ${this.part.unit}`).fontSize(KICKER_SIZE).fontColor($r('app.color.accent_text'))
            Text(this.part.name).fontSize(TITLE_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
            Text(`${this.part.brand} · артикул ${this.part.article}`).fontSize(CAPTION_SIZE)
              .fontColor($r('app.color.muted'))
            Text(this.part.description).fontSize(BODY_SIZE).fontColor($r('app.color.copy_soft'))
            Text(formatMoney(this.part.price)).fontSize(TITLE_SIZE).fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.copy'))
          }
          Row({ space: GAP }) {
            Text('Количество').fontSize(BODY_SIZE).fontColor($r('app.color.copy')).layoutWeight(1)
            Counter() {
              Text(`${this.quantity}`).fontSize(BODY_SIZE).fontColor($r('app.color.copy'))
            }
            .enableDec(this.quantity > 1)
            .enableInc(this.quantity < MAX_QUANTITY)
            .onInc(() => this.quantity++)
            .onDec(() => this.quantity--)
          }
          .width('100%')
          AppButton({ label: `В корзину · ${formatMoney(this.part.price * this.quantity)}`,
            action: () => this.addToCart() })
          AppButton({ label: 'Перейти в корзину', secondary: true, action: () => this.nav.pushPath({ name: 'Order' }) })
        }
        .padding(PAGE_PADDING)
      }
      .align(Alignment.Top)
      .height('100%')
    }
    .title('Запчасть')
    .backgroundColor($r('app.color.ground'))
  }
}
