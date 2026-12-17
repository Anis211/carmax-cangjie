import { t } from '../../core/I18n';
import { promptAction } from '@kit.ArkUI';
import { api } from '../../core/ApiClient';
import { errorText, submissionKey, vendorLabel, withQuery } from '../../core/AdminApi';
import { ArticleProduct, ArticleResult, CostOffer, CostOffers, CostStock, CustomerPage, CustomerRow, CustomerVehicle,
  PurchaseContext, PurchaseVisit } from '../../core/AdminModels';
import { formatMoney } from '../../core/Format';
import { BODY_SIZE, CAPTION_SIZE, CONTROL_HEIGHT, CONTROL_RADIUS, GAP, PAGE_PADDING } from '../../core/Theme';
import { caption, ChipOption, ChipRow, errorLine, SearchField, sectionTitle } from '../../components/AdminKit';
import { AppButton } from '../../components/AppButton';
import { Card } from '../../components/Card';

interface ArticleBody {
  article: string;
}

interface OffersBody {
  guid: string;
  customerId: number;
}

interface PurchaseOffer {
  guid: string;
  offerKey: string;
  stockKey: string;
  quantity: number;
  price: number;
}

interface PurchaseBody {
  submissionKey: string;
  customerId: number;
  vin: string;
  reservationId: number | null;
  offer: PurchaseOffer;
}

interface Picked {
  offer: CostOffer;
  stock: CostStock;
}

@Component
export struct AdminPurchase {
  @Consume('nav') nav: NavPathStack;
  @State customers: CustomerRow[] = [];
  @State customer: CustomerRow | null = null;
  @State context: PurchaseContext | null = null;
  @State vin: string = '';
  @State visit: string = '';
  @State article: string = '';
  @State products: ArticleProduct[] = [];
  @State guid: string = '';
  @State offers: CostOffers | null = null;
  @State picked: Picked | null = null;
  @State quantity: number = 1;
  @State error: string = '';
  @State busy: boolean = false;
  submission: string = submissionKey();

  async findCustomers(q: string): Promise<void> {
    try {
      this.customers = (await api<CustomerPage>('GET', withQuery('/api/admin/workspace/crm', [['q', q]]))).customers;
      this.error = '';
    } catch (e) {
      this.error = errorText(e);
    }
  }

  async choose(customer: CustomerRow): Promise<void> {
    this.customer = customer;
    try {
      this.context = await api<PurchaseContext>('GET', withQuery('/api/admin/workspace/procurement/context',
        [['customerId', `${customer.id}`]]));
    } catch (e) {
      this.error = errorText(e);
    }
  }

  async searchArticle(text: string): Promise<void> {
    if (text === '') {
      return;
    }
    this.busy = true;
    this.offers = null;
    this.picked = null;
    try {
      const body: ArticleBody = { article: text };
      this.products = (await api<ArticleResult>('POST', '/api/admin/workspace/procurement/article',
        body as Object as Record<string, Object>)).products;
      this.error = this.products.length === 0 ? t('Поставщик не нашёл этот артикул') : '';
    } catch (e) {
      this.error = errorText(e);
    } finally {
      this.busy = false;
    }
  }

  async openProduct(product: ArticleProduct): Promise<void> {
    this.busy = true;
    this.guid = product.guid;
    this.picked = null;
    try {
      const body: OffersBody = { guid: product.guid, customerId: this.customer?.id ?? 0 };
      this.offers = await api<CostOffers>('POST', '/api/admin/workspace/procurement/offers',
        body as Object as Record<string, Object>);
      this.error = '';
    } catch (e) {
      this.error = errorText(e);
    } finally {
      this.busy = false;
    }
  }

  async buy(): Promise<void> {
    const picked = this.picked;
    const customer = this.customer;
    if (picked === null || customer === null) {
      return;
    }
    this.busy = true;
    try {
      const body: PurchaseBody = { submissionKey: this.submission, customerId: customer.id, vin: this.vin,
        reservationId: this.visit === '' ? null : Number(this.visit),
        offer: { guid: this.guid, offerKey: picked.offer.key, stockKey: picked.stock.key, quantity: this.quantity,
          price: picked.stock.price } };
      await api<Object>('POST', '/api/admin/workspace/procurement', body as Object as Record<string, Object>);
      promptAction.showToast({ message: t('Закупка создана') });
      this.nav.pop();
    } catch (e) {
      this.error = errorText(e);
      this.submission = submissionKey();
    } finally {
      this.busy = false;
    }
  }

  vehicleChips(): ChipOption[] {
    const options: ChipOption[] = [{ id: '', label: t('Без автомобиля') }];
    (this.context?.vehicles ?? []).forEach((vehicle: CustomerVehicle) => {
      options.push({ id: vehicle.vin, label: `${vehicle.label ?? t('Автомобиль')} · ${vehicle.vin}` });
    });
    return options;
  }

  visitChips(): ChipOption[] {
    const options: ChipOption[] = [{ id: '', label: t('Без ремонта') }];
    (this.context?.visits ?? []).forEach((visit: PurchaseVisit) => {
      options.push({ id: `${visit.id}`, label: t('Ремонт #{0}{1}', visit.id, visit.label !== null ? ` · ${visit.label}` : '') });
    });
    return options;
  }

  @Builder
  offerCard(offer: CostOffer) {
    Card() {
      Text(`${offer.brand} ${offer.article}`).fontSize(BODY_SIZE).fontWeight(FontWeight.Medium).fontColor($r('app.color.copy'))
      caption(`${offer.name} · ${vendorLabel(offer.supplier)}`)
      ForEach(offer.stocks, (stock: CostStock) => {
        Row({ space: GAP }) {
          Column({ space: 2 }) {
            Text(`${formatMoney(stock.price)}${stock.margin !== null ? t(' · маржа {0}', formatMoney(stock.margin)) : ''}`)
              .fontSize(CAPTION_SIZE).fontColor($r('app.color.copy'))
            caption(`${stock.warehouse ?? stock.city} · ${stock.delivery}${stock.inventory !== null ? t(' · {0} шт.', stock.inventory) : ''}`)
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
          Text(this.picked?.offer.key === offer.key && this.picked?.stock.key === stock.key ? t('Выбрано') : t('Выбрать'))
            .fontSize(CAPTION_SIZE).fontColor($r('app.color.accent_text'))
        }
        .width('100%')
        .onClick(() => {
          const choice: Picked = { offer: offer, stock: stock };
          this.picked = choice;
        })
      }, (stock: CostStock) => stock.key)
    }
  }

  build() {
    NavDestination() {
      Scroll() {
        Column({ space: GAP }) {
          errorLine(this.error)
          sectionTitle(t('1. Клиент'))
          if (this.customer === null) {
            SearchField({ placeholder: t('Имя, телефон или VIN клиента'), onSearch: (text: string) => this.findCustomers(text) })
            ForEach(this.customers, (customer: CustomerRow) => {
              Row() {
                Column({ space: 2 }) {
                  Text(customer.name).fontSize(BODY_SIZE).fontColor($r('app.color.copy'))
                  caption(customer.phone ?? t('без телефона'))
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)
                Text(t('Выбрать')).fontSize(CAPTION_SIZE).fontColor($r('app.color.accent_text'))
              }
              .width('100%')
              .onClick(() => this.choose(customer))
            }, (customer: CustomerRow) => `${customer.id}`)
          } else {
            Row() {
              Text(`${this.customer.name} · ${this.customer.phone ?? ''}`).fontSize(BODY_SIZE).fontColor($r('app.color.copy'))
                .layoutWeight(1)
              Text(t('Сменить')).fontSize(CAPTION_SIZE).fontColor($r('app.color.accent_text')).onClick(() => {
                this.customer = null;
                this.context = null;
              })
            }
            .width('100%')
            caption(t('Автомобиль'))
            ChipRow({ options: this.vehicleChips(), selected: this.vin, onSelect: (id: string) => {
              this.vin = id;
            } })
            caption(t('Привязать к ремонту'))
            ChipRow({ options: this.visitChips(), selected: this.visit, onSelect: (id: string) => {
              this.visit = id;
            } })
            sectionTitle(t('2. Деталь'))
            SearchField({ placeholder: t('Артикул детали'), onSearch: (text: string) => this.searchArticle(text) })
            if (this.busy) {
              LoadingProgress().width(32).height(32).color($r('app.color.accent'))
            }
            if (this.offers === null) {
              ForEach(this.products, (product: ArticleProduct) => {
                Row() {
                  Column({ space: 2 }) {
                    Text(`${product.brand} ${product.article}`).fontSize(BODY_SIZE).fontColor($r('app.color.copy'))
                    caption(t('{0}{1} · складов {2}', product.name, product.exact ? t(' · точное совпадение') : '', product.stockCount))
                  }
                  .alignItems(HorizontalAlign.Start)
                  .layoutWeight(1)
                  Text(t('Цены ›')).fontSize(CAPTION_SIZE).fontColor($r('app.color.accent_text'))
                }
                .width('100%')
                .onClick(() => this.openProduct(product))
              }, (product: ArticleProduct) => product.guid)
            } else {
              Text(t('‹ К списку деталей')).fontSize(CAPTION_SIZE).fontColor($r('app.color.accent_text')).onClick(() => {
                this.offers = null;
              })
              if (this.offers.discountPercent > 0) {
                caption(t('Цены со скидкой клиента {0}%', this.offers.discountPercent))
              }
              ForEach(this.offers.originals.concat(this.offers.analogs), (offer: CostOffer) => {
                this.offerCard(offer)
              }, (offer: CostOffer) => offer.key)
            }
            if (this.picked !== null) {
              sectionTitle(t('3. Количество'))
              Row({ space: GAP }) {
                AppButton({ label: '−', secondary: true, ready: this.quantity > 1, action: () => {
                  this.quantity -= 1;
                } }).width(56)
                Text(t('{0} шт. · {1}', this.quantity, formatMoney(this.picked.stock.price * this.quantity))).fontSize(BODY_SIZE)
                  .fontColor($r('app.color.copy')).layoutWeight(1).textAlign(TextAlign.Center)
                AppButton({ label: '+', secondary: true, ready: this.quantity < 99, action: () => {
                  this.quantity += 1;
                } }).width(56)
              }
              .width('100%')
              .height(CONTROL_HEIGHT)
              .borderRadius(CONTROL_RADIUS)
              AppButton({ label: t('Создать закупку'), loading: this.busy, action: () => this.buy() })
            }
          }
        }
        .alignItems(HorizontalAlign.Start)
        .padding(PAGE_PADDING)
      }
      .align(Alignment.Top)
      .height('100%')
    }
    .title(t('Новая закупка'))
    .backgroundColor($r('app.color.ground'))
  }
}
