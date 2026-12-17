import { t } from '../../core/I18n';
import { promptAction } from '@kit.ArkUI';
import { api } from '../../core/ApiClient';
import { errorText, submissionKey, vendorLabel, withQuery } from '../../core/AdminApi';
import { ArticleProduct, ArticleResult, CostOffer, CostOffers, CostStock, ReferenceList, ReferenceRecord, StockItem, StockList,
  VinGroup, VinHistory, VinRequest } from '../../core/AdminModels';
import { formatDate, formatMoney } from '../../core/Format';
import { BODY_SIZE, CAPTION_SIZE, CONTROL_HEIGHT, CONTROL_RADIUS, GAP, PAGE_PADDING } from '../../core/Theme';
import { caption, ChipOption, ChipRow, errorLine, metric, SearchField } from '../../components/AdminKit';
import { AppButton } from '../../components/AppButton';
import { Card } from '../../components/Card';
import { toneText } from '../../components/StatusPill';

const REFERENCE_CHIPS: ChipOption[] = [
  { id: 'active', label: t('Действующие') }, { id: 'needs_review', label: t('На проверке') }, { id: 'archived', label: t('Архив') }
];
const STOCK_CHIPS: ChipOption[] = [{ id: 'all', label: t('Все') }, { id: 'in', label: t('В наличии') }, { id: 'out', label: t('Нет') }];
const TYPE_LABELS: Map<string, string> = new Map<string, string>([['vin', 'VIN'], ['frame', t('Номер кузова')], ['other', t('Другой номер')]]);

interface ReferenceInput {
  identifier: string;
  name: string;
  make: string;
  model: string;
  yearText: string;
}

interface ReferenceBody {
  submissionKey: string;
  input: ReferenceInput;
}

interface ArchiveBody {
  submissionKey: string;
  action: string;
}

@Component
export struct AdminReference {
  @State list: ReferenceList | null = null;
  @State status: string = 'active';
  @State query: string = '';
  @State error: string = '';
  @State adding: boolean = false;
  @State identifier: string = '';
  @State name: string = '';
  @State make: string = '';
  @State model: string = '';
  @State yearText: string = '';

  aboutToAppear(): void {
    this.load();
  }

  async load(): Promise<void> {
    try {
      this.list = await api<ReferenceList>('GET', withQuery('/api/admin/workspace/reference-vehicles',
        [['status', this.status], ['q', this.query]]));
      this.error = '';
    } catch (e) {
      this.error = errorText(e);
    }
  }

  async add(): Promise<void> {
    try {
      const body: ReferenceBody = { submissionKey: submissionKey(), input: { identifier: this.identifier, name: this.name,
        make: this.make, model: this.model, yearText: this.yearText } };
      await api<Object>('POST', '/api/admin/workspace/reference-vehicles', body as Object as Record<string, Object>);
      this.adding = false;
      promptAction.showToast({ message: t('Запись добавлена') });
      await this.load();
    } catch (e) {
      this.error = errorText(e);
    }
  }

  async toggleArchive(record: ReferenceRecord): Promise<void> {
    try {
      const body: ArchiveBody = { submissionKey: submissionKey(), action: record.archivedAt === null ? 'archive' : 'restore' };
      await api<Object>('POST', `/api/admin/workspace/reference-vehicles/${record.id}`, body as Object as Record<string, Object>);
      await this.load();
    } catch (e) {
      this.error = errorText(e);
    }
  }

  @Builder
  input(placeholder: string, value: string, change: (value: string) => void) {
    TextInput({ text: value, placeholder: placeholder }).height(CONTROL_HEIGHT).borderRadius(CONTROL_RADIUS).onChange(change)
  }

  @Builder
  form() {
    Column({ space: GAP }) {
      this.input(t('VIN или номер кузова'), this.identifier, (value: string) => {
        this.identifier = value;
      })
      this.input(t('Описание'), this.name, (value: string) => {
        this.name = value;
      })
      this.input(t('Марка'), this.make, (value: string) => {
        this.make = value;
      })
      this.input(t('Модель'), this.model, (value: string) => {
        this.model = value;
      })
      this.input(t('Год, например 2010-2015'), this.yearText, (value: string) => {
        this.yearText = value;
      })
      errorLine(this.error)
      AppButton({ label: t('Сохранить'), ready: this.identifier !== '', action: () => this.add() })
    }
    .padding(PAGE_PADDING)
  }

  build() {
    NavDestination() {
      Scroll() {
        Column({ space: GAP }) {
          AppButton({ label: t('Добавить запись'), secondary: true, action: () => {
            this.adding = true;
          } })
          SearchField({ placeholder: t('VIN, номер кузова, марка или модель'), onSearch: (text: string) => {
            this.query = text;
            this.load();
          } })
          ChipRow({ options: REFERENCE_CHIPS, selected: this.status, onSelect: (id: string) => {
            this.status = id;
            this.load();
          } })
          errorLine(this.error)
          if (this.list !== null) {
            caption(t('Найдено записей: {0}', this.list.total))
            ForEach(this.list.records, (record: ReferenceRecord) => {
              Card() {
                Text(record.identifier).fontSize(BODY_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
                caption(`${TYPE_LABELS.get(record.identifierType) ?? record.identifierType} · ${[record.make ?? '', record.model ?? '',
                  record.yearText ?? ''].filter((part: string) => part !== '').join(' ')}`)
                if (record.name !== null) {
                  caption(record.name)
                }
                if (record.status === 'needs_review') {
                  Text(t('Требует проверки')).fontSize(CAPTION_SIZE).fontColor(toneText('warning'))
                }
                Text(record.archivedAt === null ? t('В архив') : t('Вернуть из архива')).fontSize(CAPTION_SIZE)
                  .fontColor($r('app.color.accent_text')).onClick(() => this.toggleArchive(record))
              }
            }, (record: ReferenceRecord) => `${record.id}:${record.archivedAt ?? ''}`)
          }
        }
        .alignItems(HorizontalAlign.Start)
        .padding(PAGE_PADDING)
      }
      .align(Alignment.Top)
      .height('100%')
      .bindSheet($$this.adding, this.form(), { detents: [SheetSize.LARGE] })
    }
    .title(t('База VIN'))
    .backgroundColor($r('app.color.ground'))
  }
}

@Component
export struct AdminStock {
  @State list: StockList | null = null;
  @State stock: string = 'all';
  @State query: string = '';
  @State error: string = '';

  aboutToAppear(): void {
    this.load();
  }

  async load(): Promise<void> {
    try {
      this.list = await api<StockList>('GET', withQuery('/api/admin/workspace/warehouse-stock',
        [['stock', this.stock], ['q', this.query]]));
      this.error = '';
    } catch (e) {
      this.error = errorText(e);
    }
  }

  build() {
    NavDestination() {
      Scroll() {
        Column({ space: GAP }) {
          SearchField({ placeholder: t('Артикул, название или бренд'), onSearch: (text: string) => {
            this.query = text;
            this.load();
          } })
          ChipRow({ options: STOCK_CHIPS, selected: this.stock, onSelect: (id: string) => {
            this.stock = id;
            this.load();
          } })
          errorLine(this.error)
          if (this.list !== null) {
            Row({ space: GAP }) {
              metric(`${this.list.summary.inStock}`, t('в наличии'))
              metric(`${this.list.summary.outOfStock}`, t('нет · на проверке {0}', this.list.summary.needsReview))
            }
            .width('100%')
            if (this.list.summary.total === 0) {
              caption(t('Остатки склада ещё не загружены.'))
            }
            ForEach(this.list.items, (item: StockItem) => {
              Row({ space: GAP }) {
                Column({ space: 2 }) {
                  Text(item.name ?? item.article ?? '').fontSize(BODY_SIZE).fontColor($r('app.color.copy'))
                  caption(`${item.brand ?? ''} · ${item.article ?? ''}${item.price !== null ? ` · ${formatMoney(item.price)}` : ''}`)
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)
                Text(`${item.quantity ?? '—'} ${item.unit ?? t('шт.')}`).fontSize(BODY_SIZE)
                  .fontColor((item.quantity ?? 0) > 0 ? $r('app.color.copy') : toneText('danger'))
              }
              .width('100%')
            }, (item: StockItem) => `${item.id}`)
          }
        }
        .alignItems(HorizontalAlign.Start)
        .padding(PAGE_PADDING)
      }
      .align(Alignment.Top)
      .height('100%')
    }
    .title(t('Складские остатки'))
    .backgroundColor($r('app.color.ground'))
  }
}

interface ArticleBody {
  article: string;
}

interface GuidBody {
  guid: string;
}

@Component
export struct AdminSupplierStock {
  @State products: ArticleProduct[] = [];
  @State offers: CostOffers | null = null;
  @State error: string = '';
  @State busy: boolean = false;

  async search(text: string): Promise<void> {
    if (text === '') {
      return;
    }
    this.busy = true;
    this.offers = null;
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

  async open(product: ArticleProduct): Promise<void> {
    this.busy = true;
    try {
      const body: GuidBody = { guid: product.guid };
      this.offers = await api<CostOffers>('POST', '/api/admin/catalog/part', body as Object as Record<string, Object>);
      this.error = '';
    } catch (e) {
      this.error = errorText(e);
    } finally {
      this.busy = false;
    }
  }

  build() {
    NavDestination() {
      Scroll() {
        Column({ space: GAP }) {
          SearchField({ placeholder: t('Артикул детали'), onSearch: (text: string) => this.search(text) })
          if (this.busy) {
            LoadingProgress().width(32).height(32).color($r('app.color.accent'))
          }
          errorLine(this.error)
          if (this.offers === null) {
            ForEach(this.products, (product: ArticleProduct) => {
              Row() {
                Column({ space: 2 }) {
                  Text(`${product.brand} ${product.article}`).fontSize(BODY_SIZE).fontColor($r('app.color.copy'))
                  caption(t('{0} · складов {1}', product.name, product.stockCount))
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)
                Text(t('Наличие ›')).fontSize(CAPTION_SIZE).fontColor($r('app.color.accent_text'))
              }
              .width('100%')
              .onClick(() => this.open(product))
            }, (product: ArticleProduct) => product.guid)
          } else {
            Text(t('‹ К списку')).fontSize(CAPTION_SIZE).fontColor($r('app.color.accent_text')).onClick(() => {
              this.offers = null;
            })
            ForEach(this.offers.originals.concat(this.offers.analogs), (offer: CostOffer) => {
              Card() {
                Text(`${offer.brand} ${offer.article}`).fontSize(BODY_SIZE).fontWeight(FontWeight.Medium).fontColor($r('app.color.copy'))
                caption(`${offer.name} · ${vendorLabel(offer.supplier)}`)
                ForEach(offer.stocks, (stock: CostStock) => {
                  caption(`${stock.warehouse ?? stock.city} · ${stock.delivery} · ${formatMoney(stock.price)}` +
                    `${stock.cost !== null ? t(' · закупка {0}', formatMoney(stock.cost)) : ''}${stock.inventory !== null ? t(' · {0} шт.', stock.inventory) : ''}`)
                }, (stock: CostStock) => stock.key)
              }
            }, (offer: CostOffer) => offer.key)
          }
        }
        .alignItems(HorizontalAlign.Start)
        .padding(PAGE_PADDING)
      }
      .align(Alignment.Top)
      .height('100%')
    }
    .title(t('Наличие у поставщиков'))
    .backgroundColor($r('app.color.ground'))
  }
}

interface PhoneBody {
  phone: string;
}

@Component
export struct AdminVinHistory {
  @Consume('nav') nav: NavPathStack;
  @State groups: VinGroup[] = [];
  @State filter: string = '';
  @State error: string = '';
  @State editing: string = '';
  @State phone: string = '';

  aboutToAppear(): void {
    this.load();
  }

  async load(): Promise<void> {
    try {
      this.groups = (await api<VinHistory>('GET', withQuery('/api/admin/vin-records', [['limit', '100']]))).vinData;
      this.error = '';
    } catch (e) {
      this.error = errorText(e);
    }
  }

  async savePhone(vin: string): Promise<void> {
    try {
      const body: PhoneBody = { phone: this.phone };
      await api<Object>('PATCH', `/api/admin/vin-records/${vin}`, body as Object as Record<string, Object>);
      this.editing = '';
      await this.load();
    } catch (e) {
      this.error = errorText(e);
    }
  }

  async remove(vin: string, request: VinRequest): Promise<void> {
    try {
      await api<Object>('DELETE', `/api/admin/vin-records/${vin}/${request.id}`);
      await this.load();
    } catch (e) {
      this.error = errorText(e);
    }
  }

  visible(): VinGroup[] {
    const needle = this.filter.toLowerCase();
    return needle === '' ? this.groups : this.groups.filter((group: VinGroup) =>
    group.vin.toLowerCase().includes(needle) || (group.phone ?? '').includes(needle));
  }

  build() {
    NavDestination() {
      Scroll() {
        Column({ space: GAP }) {
          SearchField({ placeholder: t('VIN или телефон'), onSearch: (text: string) => {
            this.filter = text;
          } })
          errorLine(this.error)
          if (this.groups.length === 0) {
            caption(t('Сохранённых подборов пока нет.'))
          }
          ForEach(this.visible(), (group: VinGroup) => {
            Card() {
              Text(group.vin).fontSize(BODY_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
              if (this.editing === group.vin) {
                Row({ space: GAP }) {
                  TextInput({ text: this.phone, placeholder: t('Телефон клиента') }).type(InputType.PhoneNumber).layoutWeight(1)
                    .height(CONTROL_HEIGHT).onChange((value: string) => {
                      this.phone = value;
                    })
                  Text(t('Сохранить')).fontSize(CAPTION_SIZE).fontColor($r('app.color.accent_text')).onClick(() => this.savePhone(group.vin))
                }
                .width('100%')
              } else {
                Text(group.phone ?? t('Телефон не указан — указать')).fontSize(CAPTION_SIZE).fontColor($r('app.color.accent_text'))
                  .onClick(() => {
                    this.editing = group.vin;
                    this.phone = group.phone ?? '';
                  })
              }
              ForEach(group.requests, (request: VinRequest) => {
                Row() {
                  caption(`${formatDate(request.createdAt)} · ${request.part ?? t('Подбор')}`)
                  Blank()
                  Text(t('Удалить')).fontSize(CAPTION_SIZE).fontColor(toneText('danger')).onClick(() => this.remove(group.vin, request))
                }
                .width('100%')
              }, (request: VinRequest) => `${request.id}`)
              Text(t('Открыть каталог по VIN ›')).fontSize(CAPTION_SIZE).fontColor($r('app.color.accent_text'))
                .onClick(() => this.nav.pushPath({ name: 'Catalog', param: group.vin }))
            }
          }, (group: VinGroup) => `${group.vin}:${group.requests.length}:${group.phone ?? ''}`)
        }
        .alignItems(HorizontalAlign.Start)
        .padding(PAGE_PADDING)
      }
      .align(Alignment.Top)
      .height('100%')
    }
    .title(t('История поиска'))
    .backgroundColor($r('app.color.ground'))
  }
}
