import { t } from '../../core/I18n';
import { promptAction } from '@kit.ArkUI';
import { util } from '@kit.ArkTS';
import { api, ApiError } from '../../core/ApiClient';
import { CartReply, CatalogOffer, OfferStock, PartOffersResult, PartQuery } from '../../core/Models';
import { formatMoney } from '../../core/Format';
import { BODY_SIZE, CAPTION_SIZE, GAP, HEADING_SIZE, KICKER_SIZE, PAGE_PADDING, TITLE_SIZE } from '../../core/Theme';
import { AppButton } from '../../components/AppButton';
import { Card } from '../../components/Card';
import { EmptyState } from '../../components/EmptyState';
import { explain } from './Catalog';

const ADD_ERRORS: Map<string, string> = new Map<string, string>([
  ['price_changed', t('Цена изменилась — обновите предложения.')],
  ['offer_unavailable', t('Это предложение больше недоступно — обновите список.')],
  ['not_enough_stock', t('На складе меньше, чем вы хотите добавить.')]
]);

const PARTS_SHOP_STREET = t('ул. Петрова 23');

function stockText(stock: OfferStock): string {
  const parts: string[] = [PARTS_SHOP_STREET];
  if (stock.delivery !== '') {
    parts.push(stock.delivery);
  }
  if (stock.inventory !== null && stock.inventory > 0) {
    parts.push(t('в наличии {0} шт', stock.inventory));
  } else if (stock.inventory === null) {
    parts.push(t('наличие уточняется'));
  }
  if (stock.multiplicity > 1) {
    parts.push(t('продаётся по {0} шт', stock.multiplicity));
  }
  return parts.join(' · ');
}

@Component
export struct PartPage {
  @Consume('nav') nav: NavPathStack;
  @Prop query: PartQuery;
  @State result: PartOffersResult | null = null;
  @State error: string = '';
  @State loading: boolean = true;
  @State adding: string = '';

  aboutToAppear(): void {
    this.load();
  }

  async load(): Promise<void> {
    this.loading = true;
    this.error = '';
    try {
      this.result = await api<PartOffersResult>('POST', '/api/account/catalog/offers', { 'guid': this.query.guid });
    } catch (e) {
      this.error = explain(e);
    } finally {
      this.loading = false;
    }
  }

  async add(offer: CatalogOffer, stock: OfferStock): Promise<void> {
    this.adding = `${offer.key}:${stock.key}`;
    try {
      const vehicle: Record<string, Object> = { 'vin': this.query.vin, 'label': this.query.label };
      await api<CartReply>('POST', '/api/account/catalog/cart', {
        'guid': this.query.guid, 'offerKey': offer.key, 'stockKey': stock.key, 'quantity': stock.multiplicity,
        'price': stock.price, 'vehicle': vehicle, 'mutationId': util.generateRandomUUID(true)
      });
      promptAction.showToast({ message: t('В корзине: {0} {1}', offer.brand, offer.name) });
    } catch (e) {
      const data = (e as ApiError).data;
      const code = typeof data['code'] === 'string' ? data['code'] as string : '';
      promptAction.showToast({ message: ADD_ERRORS.get(code) ?? (e as ApiError).message });
      if (code === 'price_changed' || code === 'offer_unavailable') {
        this.load();
      }
    } finally {
      this.adding = '';
    }
  }

  @Builder
  offerCard(offer: CatalogOffer) {
    Card() {
      Text(offer.isOriginal ? t('Оригинал') : t('Аналог')).fontSize(KICKER_SIZE).fontColor($r('app.color.accent_text'))
      Text(offer.brand).fontSize(BODY_SIZE).fontWeight(FontWeight.Medium).fontColor($r('app.color.copy'))
      Text(offer.name).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
      ForEach(offer.stocks, (stock: OfferStock) => {
        Row({ space: GAP }) {
          Column({ space: 2 }) {
            if (stock.listPrice !== null) {
              Text(formatMoney(stock.listPrice)).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
                .decoration({ type: TextDecorationType.LineThrough })
            }
            Text(formatMoney(stock.price)).fontSize(HEADING_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
            Text(stockText(stock)).fontSize(CAPTION_SIZE).fontColor($r('app.color.copy_soft'))
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
          AppButton({ label: t('В корзину'), loading: this.adding === `${offer.key}:${stock.key}`,
            ready: this.adding === '', action: () => this.add(offer, stock) })
            .width('40%')
        }
        .width('100%')
      }, (stock: OfferStock) => stock.key)
    }
  }

  build() {
    NavDestination() {
      Scroll() {
        Column({ space: GAP }) {
          Text(this.query.name !== '' ? this.query.name : t('Запчасть')).fontSize(TITLE_SIZE).fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.copy'))
          if (this.query.label !== '') {
            Text(t('Для {0}', this.query.label)).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
          }
          if (this.loading) {
            Text(t('Спрашиваем цены у поставщиков…')).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
            LoadingProgress().width(48).height(48).color($r('app.color.accent'))
          } else if (this.error !== '') {
            EmptyState({ title: t('Цены недоступны'), text: this.error, actionLabel: t('Повторить'), action: () => this.load() })
          } else if (this.result !== null && this.result.originals.length + this.result.analogs.length === 0) {
            EmptyState({ title: t('Предложений нет'), text: t('Поставщики не нашли эту деталь. Попробуйте позже или спросите Maxibot.') })
          }
          if (this.result !== null) {
            if (this.result.discountPercent > 0) {
              Text(t('Скидка по карте {0}% уже учтена', this.result.discountPercent)).fontSize(CAPTION_SIZE)
                .fontColor($r('app.color.accent_text'))
            }
            ForEach(this.result.originals.concat(this.result.analogs), (offer: CatalogOffer) => {
              this.offerCard(offer)
            }, (offer: CatalogOffer) => offer.key)
          }
          AppButton({ label: t('Перейти в корзину'), secondary: true, action: () => this.nav.pushPath({ name: 'Order' }) })
        }
        .padding(PAGE_PADDING)
        .alignItems(HorizontalAlign.Start)
      }
      .align(Alignment.Top)
      .height('100%')
    }
    .title(t('Предложения'))
    .backgroundColor($r('app.color.ground'))
  }
}
