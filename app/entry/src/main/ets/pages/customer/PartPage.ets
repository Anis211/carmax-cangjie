import { promptAction } from '@kit.ArkUI';
import { api, ApiError } from '../../core/ApiClient';
import { CartLine, MAX_QUANTITY, OffersResult, PartOffer, PartQuery } from '../../core/Models';
import { formatMoney } from '../../core/Format';
import { BODY_SIZE, CAPTION_SIZE, GAP, HEADING_SIZE, KICKER_SIZE, PAGE_PADDING, TITLE_SIZE } from '../../core/Theme';
import { AppButton } from '../../components/AppButton';
import { Card } from '../../components/Card';
import { EmptyState } from '../../components/EmptyState';

@Component
export struct PartPage {
  @Consume('nav') nav: NavPathStack;
  @Prop query: PartQuery;
  @StorageLink('cart') cart: CartLine[] = [];
  @State offers: PartOffer[] = [];
  @State fromSnapshot: boolean = false;
  @State error: string = '';
  @State loading: boolean = true;

  aboutToAppear(): void {
    this.load();
  }

  async load(): Promise<void> {
    this.loading = true;
    this.error = '';
    try {
      const result = await api<OffersResult>('POST', '/api/catalog/offers',
        { 'article': this.query.article, 'name': this.query.name });
      this.offers = result.offers;
      this.fromSnapshot = result.from_snapshot;
    } catch (e) {
      this.error = (e as ApiError).message;
    } finally {
      this.loading = false;
    }
  }

  addToCart(offer: PartOffer): void {
    const existing = this.cart.find((line: CartLine) => line.offer.quote_id === offer.quote_id);
    const others = this.cart.filter((line: CartLine) => line.offer.quote_id !== offer.quote_id);
    const quantity = Math.min(MAX_QUANTITY, (existing?.quantity ?? 0) + 1);
    this.cart = others.concat([{ offer: offer, quantity: quantity }]);
    promptAction.showToast({ message: `В корзине: ${offer.brand} ${offer.article} × ${quantity}` });
  }

  @Builder
  offerCard(offer: PartOffer) {
    Card() {
      Row({ space: GAP }) {
        Column({ space: 2 }) {
          Text(offer.is_original ? 'Оригинал' : 'Аналог').fontSize(KICKER_SIZE).fontColor($r('app.color.accent_text'))
          Text(`${offer.brand} · ${offer.article}`).fontSize(BODY_SIZE).fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.copy'))
          Text(offer.name).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        Column({ space: 2 }) {
          if (offer.list_price !== null) {
            Text(formatMoney(offer.list_price)).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
              .decoration({ type: TextDecorationType.LineThrough })
          }
          Text(formatMoney(offer.price)).fontSize(HEADING_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
        }
        .alignItems(HorizontalAlign.End)
      }
      .width('100%')
      Text(offer.in_stock ? `В наличии${offer.delivery_label !== null ? ` · поступит ${offer.delivery_label}` : ''}` :
        (offer.delivery_label !== null ? `Под заказ · поступит ${offer.delivery_label}` : 'Под заказ'))
        .fontSize(CAPTION_SIZE).fontColor($r('app.color.copy_soft'))
      if (offer.list_price !== null) {
        Text(`Скидка по карте ${offer.discount_percent}% уже учтена`).fontSize(CAPTION_SIZE)
          .fontColor($r('app.color.accent_text'))
      }
      AppButton({ label: 'В корзину', action: () => this.addToCart(offer) })
    }
  }

  build() {
    NavDestination() {
      Scroll() {
        Column({ space: GAP }) {
          Text(this.query.name !== '' ? this.query.name : 'Запчасть').fontSize(TITLE_SIZE).fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.copy'))
          Text(`Артикул ${this.query.article}`).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
          if (this.loading) {
            Text('Спрашиваем цены у поставщиков…').fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
            LoadingProgress().width(48).height(48).color($r('app.color.accent'))
          } else if (this.error !== '') {
            EmptyState({ title: 'Цены недоступны', text: this.error, actionLabel: 'Повторить', action: () => this.load() })
          } else if (this.offers.length === 0) {
            EmptyState({ title: 'Предложений нет', text: 'Поставщики не нашли эту деталь. Попробуйте позже или спросите Maxibot.' })
          }
          if (this.fromSnapshot) {
            Text('Часть предложений — это недавно сохранённый снимок наличия, а не подтверждённый остаток на складе прямо сейчас.')
              .fontSize(CAPTION_SIZE).fontColor($r('app.color.copy_soft'))
          }
          ForEach(this.offers, (offer: PartOffer) => {
            this.offerCard(offer)
          }, (offer: PartOffer) => offer.quote_id)
          if (this.cart.length > 0) {
            AppButton({ label: 'Перейти в корзину', secondary: true, action: () => this.nav.pushPath({ name: 'Order' }) })
          }
        }
        .padding(PAGE_PADDING)
        .alignItems(HorizontalAlign.Start)
      }
      .align(Alignment.Top)
      .height('100%')
    }
    .title('Предложения')
    .backgroundColor($r('app.color.ground'))
  }
}
