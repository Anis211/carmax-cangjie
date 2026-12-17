import { t } from '../../core/I18n';
import { api, ApiError } from '../../core/ApiClient';
import {
  FitMake, FitModel, PartQuery, ProductDetailsResult, ProductSheet, ProductSpec, ProductVariant, RelatedGroup, RelatedPart,
  RowProduct, RowProductQuery
} from '../../core/Models';
import { pluralRu } from '../../core/Format';
import { BODY_SIZE, CAPTION_SIZE, CONTROL_HEIGHT, CONTROL_RADIUS, GAP, HEADING_SIZE, PAGE_PADDING, PANEL_RADIUS } from '../../core/Theme';
import { AppButton } from '../../components/AppButton';
import { Card } from '../../components/Card';
import { EmptyState } from '../../components/EmptyState';
import { Skeleton } from '../../components/Skeleton';

const ROW_PATH = '/api/chat/offer-row-product';
const PRODUCT_PATH = '/api/catalog/product';
const GALLERY_HEIGHT = 240;
const SHEET_SKELETON = [GALLERY_HEIGHT, 48, 120];
const ERRORS: Map<string, string> = new Map<string, string>([
  ['list_expired', t('Этот список вариантов устарел. Попросите Maxibot показать его снова.')],
  ['no_row', t('Этого варианта больше нет в списке.')],
  ['no_offer', t('Этого варианта больше нет в списке.')]
]);
const OTHER_SOURCE_SPECS = t('Для этого предложения характеристики не передаются — они есть только у товаров из каталога.');
const NO_SPECS = t('Характеристики этой детали не указаны.');
const RELATED_NOTE = t('Связь указана в каталоге; это не означает, что деталь обязательна.');
const FIT_NOTE = t('Общая применимость по каталогу. Совместимость с конкретным автомобилем проверяется по VIN.');

function monthYear(value: string): string {
  return /^\d{4}-\d{2}/.test(value) ? `${value.slice(5, 7)}.${value.slice(0, 4)}` : '';
}

function yearsLabel(model: FitModel): string {
  const start = monthYear(model.from);
  const end = monthYear(model.to);
  if (start !== '' && end !== '') {
    return `${start} — ${end}`;
  }
  return start !== '' ? t('с {0}', start) : end !== '' ? t('по {0}', end) : '—';
}

@Component
export struct MaxibotProduct {
  @Consume('nav') nav: NavPathStack;
  @Prop query: RowProductQuery;
  @State variants: ProductVariant[] = [];
  @State sheet: ProductSheet | null = null;
  @State source: string = '';
  @State error: string = '';
  @State loading: boolean = true;
  @State tab: string = 'description';
  @State filter: string = '';
  @State make: string = '';
  private guest: boolean = (AppStorage.get<string>('token') ?? '') === '';

  aboutToAppear(): void {
    this.load();
  }

  async load(): Promise<void> {
    this.loading = true;
    this.error = '';
    try {
      if (this.query.guid !== '') {
        await this.open({ 'guid': this.query.guid });
        return;
      }
      const row = await api<RowProduct>('POST', ROW_PATH,
        { 'navId': this.query.navId, 'level': this.query.level, 'n': this.query.n });
      if (row.kind === 'product' && row.variant !== undefined) {
        await this.open({ 'navId': this.query.navId, 'offerIndex': row.variant.offerIndex });
      } else {
        this.variants = row.variants ?? [];
      }
    } catch (e) {
      const failure = e as ApiError;
      this.error = ERRORS.get((failure.data['code'] as string) ?? '') ?? failure.message;
    } finally {
      this.loading = false;
    }
  }

  async open(body: Record<string, Object>): Promise<void> {
    const result = await api<ProductDetailsResult>('POST', PRODUCT_PATH, body);
    this.sheet = result.product;
    this.source = result.source;
  }

  async pick(variant: ProductVariant): Promise<void> {
    this.loading = true;
    this.error = '';
    try {
      await this.open({ 'navId': this.query.navId, 'offerIndex': variant.offerIndex });
    } catch (e) {
      this.error = (e as ApiError).message;
    } finally {
      this.loading = false;
    }
  }

  related(part: RelatedPart): void {
    const next: RowProductQuery = { navId: '', level: '', n: 0, guid: part.guid, title: part.name };
    this.nav.pushPath({ name: 'MaxibotProduct', param: next });
  }

  offers(sheet: ProductSheet): void {
    const part: PartQuery = { guid: sheet.guid, name: sheet.name, vin: '', label: '' };
    this.nav.pushPath({ name: 'PartPage', param: part });
  }

  shownMakes(sheet: ProductSheet): FitMake[] {
    const needle = this.filter.trim().toLowerCase();
    return sheet.applicability.filter((make: FitMake) => this.make === '' || make.make === this.make).map((make: FitMake) => {
      const models = make.models.filter((model: FitModel) => needle === '' || model.name.toLowerCase().includes(needle) ||
        model.engines.some((engine: string) => engine.toLowerCase().includes(needle)));
      const shown: FitMake = { make: make.make, models: models };
      return shown;
    }).filter((make: FitMake) => make.models.length > 0);
  }

  @Builder
  gallery(sheet: ProductSheet) {
    if (sheet.photos.length === 0) {
      Column({ space: 6 }) {
        SymbolGlyph($r('sys.symbol.picture_on_square')).fontSize(32).fontColor([$r('app.color.muted')])
        Text(sheet.photoStatus === 'failed' ? t('Фото не загрузились') : t('Фото нет')).fontSize(CAPTION_SIZE)
          .fontColor($r('app.color.muted'))
      }
      .width('100%')
      .height(GALLERY_HEIGHT / 2)
      .justifyContent(FlexAlign.Center)
      .borderRadius(PANEL_RADIUS)
      .backgroundColor($r('app.color.panel'))
    } else {
      Swiper() {
        ForEach(sheet.photos, (path: string) => {
          Image(`${AppStorage.get<string>('serverUrl')}${path}`)
            .objectFit(ImageFit.Contain)
            .width('100%')
            .height(GALLERY_HEIGHT)
            .accessibilityText(t('Фото: {0}', sheet.name))
        }, (path: string) => path)
      }
      .indicator(sheet.photos.length > 1)
      .loop(false)
      .height(GALLERY_HEIGHT)
      .borderRadius(PANEL_RADIUS)
      .backgroundColor($r('app.color.panel'))
    }
  }

  @Builder
  tabButton(id: string, label: string) {
    Button(label, { type: ButtonType.Normal })
      .layoutWeight(1)
      .height(CONTROL_HEIGHT)
      .borderRadius(CONTROL_RADIUS)
      .fontSize(CAPTION_SIZE)
      .backgroundColor(this.tab === id ? $r('app.color.accent_wash') : Color.Transparent)
      .fontColor(this.tab === id ? $r('app.color.accent_text') : $r('app.color.copy_soft'))
      .onClick(() => this.tab = id)
  }

  @Builder
  description(sheet: ProductSheet) {
    Column({ space: GAP }) {
      Card() {
        Text(t('Характеристики')).fontSize(BODY_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
        if (this.source === 'other') {
          Text(OTHER_SOURCE_SPECS).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
        } else if (sheet.characteristics.length === 0) {
          Text(NO_SPECS).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
        } else {
          ForEach(sheet.characteristics, (spec: ProductSpec) => {
            Row({ space: GAP }) {
              Text(spec.name).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted')).layoutWeight(1)
              Text(spec.value).fontSize(CAPTION_SIZE).fontColor($r('app.color.copy')).layoutWeight(1)
            }
            .width('100%')
            .alignItems(VerticalAlign.Top)
          }, (spec: ProductSpec, index: number) => `${index}-${spec.name}`)
        }
      }
      ForEach(sheet.related, (group: RelatedGroup) => {
        Card() {
          Text(group.title).fontSize(BODY_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
          Text(RELATED_NOTE).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
          ForEach(group.parts, (part: RelatedPart) => {
            Row({ space: 8 }) {
              Text(part.brand).fontSize(CAPTION_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
              Text(part.name).fontSize(CAPTION_SIZE).fontColor($r('app.color.copy_soft')).layoutWeight(1)
              if (part.guid !== '') {
                SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(CAPTION_SIZE).fontColor([$r('app.color.muted')])
              }
            }
            .width('100%')
            .height(CONTROL_HEIGHT)
            .enabled(part.guid !== '')
            .accessibilityText(t('Фото и характеристики: {0} {1}', part.brand, part.name))
            .onClick(() => this.related(part))
          }, (part: RelatedPart) => `${part.guid}|${part.brand}|${part.article}`)
        }
      }, (group: RelatedGroup) => group.bucket)
      if (sheet.guid !== '' && !this.guest) {
        AppButton({ label: t('Предложения и аналоги'), secondary: true, action: () => this.offers(sheet) })
      }
    }
  }

  @Builder
  applicability(sheet: ProductSheet) {
    Column({ space: GAP }) {
      Text(FIT_NOTE).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
      if (this.source === 'other') {
        EmptyState({ title: t('Применимость недоступна'), text: t('Для этого предложения поставщик не передаёт список автомобилей.') })
      } else if (sheet.applicability.length === 0) {
        EmptyState({ title: t('Применимость не указана'), text: t('Список автомобилей для этой детали не передан.') })
      } else {
        if (sheet.applicability.length > 1) {
          Flex({ wrap: FlexWrap.Wrap }) {
            ForEach([''].concat(sheet.applicability.map((make: FitMake) => make.make)), (name: string) => {
              Button(name === '' ? t('Все марки ({0})', sheet.applicability.length) : name, { type: ButtonType.Normal })
                .height(CONTROL_HEIGHT)
                .borderRadius(CONTROL_RADIUS)
                .fontSize(CAPTION_SIZE)
                .margin({ right: 8, bottom: 8 })
                .backgroundColor(this.make === name ? $r('app.color.accent_wash') : $r('app.color.panel'))
                .fontColor(this.make === name ? $r('app.color.accent_text') : $r('app.color.copy_soft'))
                .onClick(() => this.make = name)
            }, (name: string) => name)
          }
        }
        TextInput({ text: this.filter, placeholder: t('Модель или двигатель, например Sorento или G4KE') })
          .height(CONTROL_HEIGHT)
          .borderRadius(CONTROL_RADIUS)
          .onChange((value: string) => this.filter = value)
        if (this.shownMakes(sheet).length === 0) {
          Text(t('Ничего не найдено по этому фильтру.')).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
        }
        ForEach(this.shownMakes(sheet), (make: FitMake) => {
          Card() {
            Text(make.make).fontSize(BODY_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
            ForEach(make.models, (model: FitModel) => {
              Column({ space: 2 }) {
                Text(`${model.name === '' ? '—' : model.name} · ${yearsLabel(model)}`).fontSize(CAPTION_SIZE)
                  .fontWeight(FontWeight.Medium).fontColor($r('app.color.copy'))
                Text(model.engines.length > 0 ? model.engines.join(', ') : '—').fontSize(CAPTION_SIZE)
                  .fontColor($r('app.color.muted'))
              }
              .alignItems(HorizontalAlign.Start)
              .width('100%')
            }, (model: FitModel, index: number) => `${index}-${model.name}`)
          }
        }, (make: FitMake) => make.make)
      }
    }
  }

  @Builder
  variantList() {
    Text(t('В этой строке несколько товаров — выберите один.')).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
    ForEach(this.variants, (variant: ProductVariant) => {
      Row({ space: GAP }) {
        Column({ space: 4 }) {
          Text(variant.isOriginal ? t('{0} · оригинал', variant.brand) : variant.brand).fontSize(BODY_SIZE)
            .fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
          Text(variant.name).fontSize(CAPTION_SIZE).fontColor($r('app.color.copy_soft'))
          Text([`${variant.offerCount} ${pluralRu(variant.offerCount, t('предложение'), t('предложения'), t('предложений'))}`]
            .concat(variant.cities).join(' · ')).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(BODY_SIZE).fontColor([$r('app.color.muted')])
      }
      .width('100%')
      .padding(12)
      .borderRadius(CONTROL_RADIUS)
      .backgroundColor($r('app.color.panel'))
      .onClick(() => this.pick(variant))
    }, (variant: ProductVariant) => `${variant.offerIndex}`)
  }

  build() {
    NavDestination() {
      Scroll() {
        Column({ space: GAP }) {
          if (this.loading) {
            Skeleton({ blocks: SHEET_SKELETON })
          } else if (this.error !== '') {
            EmptyState({ title: t('Не удалось открыть товар'), text: this.error, actionLabel: t('Повторить'), action: () => this.load() })
          } else if (this.sheet !== null) {
            this.gallery(this.sheet)
            Column({ space: 4 }) {
              Text(this.sheet.isOriginal ? t('{0} · оригинал', this.sheet.brand) : this.sheet.brand).fontSize(CAPTION_SIZE)
                .fontWeight(FontWeight.Bold).fontColor($r('app.color.accent_text'))
              Text(this.sheet.name).fontSize(HEADING_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
              if (this.sheet.category !== '') {
                Text(this.sheet.category).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
              }
            }
            .alignItems(HorizontalAlign.Start)
            .width('100%')
            Row({ space: 8 }) {
              this.tabButton('description', t('Описание'))
              this.tabButton('applicability', t('Применимость'))
            }
            .width('100%')
            if (this.tab === 'description') {
              this.description(this.sheet)
            } else {
              this.applicability(this.sheet)
            }
          } else {
            this.variantList()
          }
        }
        .padding(PAGE_PADDING)
        .alignItems(HorizontalAlign.Start)
      }
      .align(Alignment.Top)
      .height('100%')
      .backgroundColor($r('app.color.ground'))
    }
    .title(this.sheet?.name ?? (this.query.title === '' ? t('Товар') : this.query.title))
  }
}
